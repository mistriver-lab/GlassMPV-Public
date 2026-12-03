import Foundation

struct SubtitleCue: Identifiable, Equatable, Sendable {
    let id: Int
    let startTime: Double
    let endTime: Double
    let text: String
}

enum SubtitleAppearancePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case cinemaSoft = "影院柔边"
    case theaterWarm = "院线柔黄"
    case frostedMist = "轻雾柔衬"
    case minimalClear = "极简净透"

    var id: Self { self }
}

enum SubtitleFontDesign: String, CaseIterable, Identifiable, Codable, Sendable {
    case sans = "影院黑体"
    case serif = "电影宋体"
    case rounded = "柔和圆体"

    var id: Self { self }
}

enum SubtitleColorPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case softWhite = "柔白"
    case pureWhite = "亮白"
    case yellow = "暖黄"
    case cyan = "晶青"

    var id: Self { self }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? Self.softWhite.rawValue
        if raw == "纯白" {
            self = .softWhite
        } else {
            self = SubtitleColorPreset(rawValue: raw) ?? .softWhite
        }
    }
}

struct SubtitleStyleSettings: Codable, Equatable, Sendable {
    var fontSize: Double = 21.0
    var bottomPadding: Double = 22.0
    var timeOffsetSeconds: Double = 0.0
    var backgroundOpacity: Double = 0.0
    var outlineWidth: Double = 1.6
    var shadowStrength: Double = 0.85
    var textOpacity: Double = 0.94
    var colorPreset: SubtitleColorPreset = .softWhite
    var fontDesign: SubtitleFontDesign = .sans
    var bilingualHierarchy: Bool = true
    var appearancePreset: SubtitleAppearancePreset = .cinemaSoft
    var preferredEncoding: SubtitleTextEncodingOption = .auto
    var convertTraditionalToSimplified: Bool = false

    static let `default` = SubtitleStyleSettings()

    enum CodingKeys: String, CodingKey {
        case fontSize
        case bottomPadding
        case timeOffsetSeconds
        case backgroundOpacity
        case outlineWidth
        case shadowStrength
        case textOpacity
        case colorPreset
        case fontDesign
        case bilingualHierarchy
        case appearancePreset
        case preferredEncoding
        case convertTraditionalToSimplified
    }

    init(
        fontSize: Double = 21.0,
        bottomPadding: Double = 22.0,
        timeOffsetSeconds: Double = 0.0,
        backgroundOpacity: Double = 0.0,
        outlineWidth: Double = 1.6,
        shadowStrength: Double = 0.85,
        textOpacity: Double = 0.94,
        colorPreset: SubtitleColorPreset = .softWhite,
        fontDesign: SubtitleFontDesign = .sans,
        bilingualHierarchy: Bool = true,
        appearancePreset: SubtitleAppearancePreset = .cinemaSoft,
        preferredEncoding: SubtitleTextEncodingOption = .auto,
        convertTraditionalToSimplified: Bool = false
    ) {
        self.fontSize = fontSize
        self.bottomPadding = bottomPadding
        self.timeOffsetSeconds = timeOffsetSeconds
        self.backgroundOpacity = backgroundOpacity
        self.outlineWidth = outlineWidth
        self.shadowStrength = shadowStrength
        self.textOpacity = textOpacity
        self.colorPreset = colorPreset
        self.fontDesign = fontDesign
        self.bilingualHierarchy = bilingualHierarchy
        self.appearancePreset = appearancePreset
        self.preferredEncoding = preferredEncoding
        self.convertTraditionalToSimplified = convertTraditionalToSimplified
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? 21.0
        self.bottomPadding = try c.decodeIfPresent(Double.self, forKey: .bottomPadding) ?? 22.0
        self.timeOffsetSeconds = try c.decodeIfPresent(Double.self, forKey: .timeOffsetSeconds) ?? 0.0
        self.backgroundOpacity = try c.decodeIfPresent(Double.self, forKey: .backgroundOpacity) ?? 0.0
        self.outlineWidth = try c.decodeIfPresent(Double.self, forKey: .outlineWidth) ?? 1.6
        self.shadowStrength = try c.decodeIfPresent(Double.self, forKey: .shadowStrength) ?? 0.85
        self.textOpacity = try c.decodeIfPresent(Double.self, forKey: .textOpacity) ?? 0.94
        self.colorPreset = try c.decodeIfPresent(SubtitleColorPreset.self, forKey: .colorPreset) ?? .softWhite
        self.fontDesign = try c.decodeIfPresent(SubtitleFontDesign.self, forKey: .fontDesign) ?? .sans
        self.bilingualHierarchy = try c.decodeIfPresent(Bool.self, forKey: .bilingualHierarchy) ?? true
        self.appearancePreset = try c.decodeIfPresent(SubtitleAppearancePreset.self, forKey: .appearancePreset) ?? .cinemaSoft
        self.preferredEncoding = try c.decodeIfPresent(SubtitleTextEncodingOption.self, forKey: .preferredEncoding) ?? .auto
        self.convertTraditionalToSimplified = try c.decodeIfPresent(Bool.self, forKey: .convertTraditionalToSimplified) ?? false
    }

    mutating func applyPreset(_ preset: SubtitleAppearancePreset) {
        appearancePreset = preset
        switch preset {
        case .cinemaSoft:
            backgroundOpacity = 0.0
            outlineWidth = 1.6
            shadowStrength = 0.85
            textOpacity = 0.94
            colorPreset = .softWhite
            fontDesign = .sans
            bilingualHierarchy = true
        case .theaterWarm:
            backgroundOpacity = 0.0
            outlineWidth = 1.5
            shadowStrength = 0.85
            textOpacity = 0.95
            colorPreset = .yellow
            fontDesign = .sans
            bilingualHierarchy = true
        case .frostedMist:
            backgroundOpacity = 0.24
            outlineWidth = 0.8
            shadowStrength = 0.55
            textOpacity = 0.96
            colorPreset = .softWhite
            fontDesign = .sans
            bilingualHierarchy = true
        case .minimalClear:
            backgroundOpacity = 0.0
            outlineWidth = 0.0
            shadowStrength = 0.95
            textOpacity = 0.93
            colorPreset = .softWhite
            fontDesign = .sans
            bilingualHierarchy = true
        }
    }
}

struct StyledSubtitleLine: Equatable, Hashable, Sendable {
    let text: String
    let isSecondary: Bool
}

enum SubtitleTextLayout: Sendable {
    static func classifyLines(_ rawBlocks: [String], bilingualHierarchy: Bool) -> [StyledSubtitleLine] {
        var flattened: [String] = []
        flattened.reserveCapacity(rawBlocks.count * 2)
        for block in rawBlocks {
            let subLines = block
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: false)
            for sub in subLines {
                let trimmed = sub.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if flattened.last != trimmed {
                    flattened.append(trimmed)
                }
            }
        }
        guard !flattened.isEmpty else { return [] }
        guard bilingualHierarchy, flattened.count >= 2 else {
            return flattened.map { StyledSubtitleLine(text: $0, isSecondary: false) }
        }

        let hasCJKLine = flattened.contains { containsCJK($0) }
        let hasPureLatinLine = flattened.contains { !containsCJK($0) && containsLatin($0) }
        guard hasCJKLine && hasPureLatinLine else {
            return flattened.map { StyledSubtitleLine(text: $0, isSecondary: false) }
        }

        return flattened.map { line in
            let isSecond = !containsCJK(line) && containsLatin(line)
            return StyledSubtitleLine(text: line, isSecondary: isSecond)
        }
    }

    private static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { s in
            (0x4E00...0x9FFF).contains(s.value)
                || (0x3400...0x4DBF).contains(s.value)
                || (0x3040...0x30FF).contains(s.value)
                || (0xAC00...0xD7AF).contains(s.value)
        }
    }

    private static func containsLatin(_ text: String) -> Bool {
        text.unicodeScalars.contains { s in
            (0x0041...0x005A).contains(s.value) || (0x0061...0x007A).contains(s.value)
        }
    }
}

enum SubtitleTrackMatcher: Sendable {
    private static let trailingLanguageTags: Set<String> = [
        "zh", "chi", "zho", "chs", "cht", "sc", "tc",
        "zh-cn", "zh-tw", "zh-hk", "zh-hans", "zh-hant",
        "cn", "tw", "hk", "gb", "big5",
        "en", "eng", "jp", "jpn", "ja", "ko", "kor",
        "ass", "srt", "vtt", "ssa", "default", "forced", "sdh"
    ]

    static func normalizedStem(_ name: String) -> String {
        var base = (name as NSString).deletingPathExtension
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        while true {
            let parts = base.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2, let last = parts.last else { break }
            if trailingLanguageTags.contains(last) || (last.count <= 8 && last.contains("&")) {
                base = parts.dropLast().joined(separator: ".")
            } else {
                break
            }
        }
        return base
    }

    static func episodeToken(in name: String) -> String? {
        let lower = name.lowercased()
        if let se = firstMatch(pattern: "s(\\d{1,2})\\s*e(\\d{1,3})", in: lower), se.count == 3 {
            let s = Int(se[1]) ?? 0
            let e = Int(se[2]) ?? 0
            return String(format: "s%02de%03d", s, e)
        }
        if let ep = firstMatch(pattern: "(?:^|[^a-z0-9])ep?(\\d{1,3})(?:[^a-z0-9]|$)", in: lower), ep.count == 2 {
            let e = Int(ep[1]) ?? 0
            return String(format: "e%03d", e)
        }
        if let zhEp = firstMatch(pattern: "第\\s*(\\d{1,3})\\s*[集话]", in: lower), zhEp.count == 2 {
            let e = Int(zhEp[1]) ?? 0
            return String(format: "e%03d", e)
        }
        return nil
    }

    static func languageScore(for name: String) -> Int {
        let lower = name.lowercased()
        let bilingualTokens = ["双语", "中英", "简英", "繁英", "chs&eng", "chs.eng", "sc&en", "chs_eng", "bilingual", "cht&eng"]
        if bilingualTokens.contains(where: { lower.contains($0) }) {
            return 45
        }
        let simplifiedTokens = ["简体", "简中", "chs", ".sc.", "_sc_", "-sc.", "zh-cn", "zh-hans", ".zh.", "中文", "中字", ".chi."]
        if simplifiedTokens.contains(where: { lower.contains($0) }) {
            return 35
        }
        let traditionalTokens = ["繁体", "繁中", "cht", ".tc.", "_tc_", "-tc.", "zh-tw", "zh-hk", "zh-hant", "big5"]
        if traditionalTokens.contains(where: { lower.contains($0) }) {
            return 25
        }
        return 0
    }

    static func score(trackName: String, videoTitle: String, isSingleVideoFolder: Bool) -> Int {
        let videoStem = normalizedStem(videoTitle)
        let trackStem = normalizedStem(trackName)
        let stemMatched = !videoStem.isEmpty
            && !trackStem.isEmpty
            && (trackStem == videoStem || trackStem.hasPrefix(videoStem) || videoStem.hasPrefix(trackStem))

        let videoEp = episodeToken(in: videoTitle)
        let trackEp = episodeToken(in: trackName)
        let episodeMatched: Bool
        if let v = videoEp, let t = trackEp {
            if v == t {
                episodeMatched = true
            } else if v.hasPrefix("s"), t.hasPrefix("e"), String(v.suffix(4)) == t {
                episodeMatched = true
            } else if t.hasPrefix("s"), v.hasPrefix("e"), String(t.suffix(4)) == v {
                episodeMatched = true
            } else {
                episodeMatched = false
            }
        } else {
            episodeMatched = false
        }

        if !stemMatched && !episodeMatched && !isSingleVideoFolder {
            return 0
        }

        var total = 0
        if stemMatched {
            total += (trackStem == videoStem ? 120 : 100)
        } else if episodeMatched {
            total += 80
        } else if isSingleVideoFolder {
            total += 40
        }

        total += languageScore(for: trackName)

        let ext = (trackName as NSString).pathExtension.lowercased()
        switch ext {
        case "ass", "ssa": total += 4
        case "srt": total += 3
        case "vtt": total += 2
        default: break
        }
        return total
    }

    static func bestAutoSelectTrack(
        from tracks: [SubtitleTrackOption],
        videoTitle: String,
        preferredTrackID: String? = nil,
        isSingleVideoFolder: Bool = false
    ) -> SubtitleTrackOption? {
        guard !tracks.isEmpty else { return nil }
        if let preferredTrackID,
           let exactPreferred = tracks.first(where: { $0.id == preferredTrackID }) {
            return exactPreferred
        }

        var bestTrack: SubtitleTrackOption?
        var bestScore = 0
        for track in tracks {
            let s = score(
                trackName: track.displayName,
                videoTitle: videoTitle,
                isSingleVideoFolder: isSingleVideoFolder
            )
            if s > bestScore {
                bestScore = s
                bestTrack = track
            }
        }
        if let bestTrack {
            return bestTrack
        }
        if tracks.count == 1 {
            return tracks.first
        }
        return nil
    }

    private static func firstMatch(pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range) else { return nil }
        var groups: [String] = []
        groups.reserveCapacity(match.numberOfRanges)
        for i in 0..<match.numberOfRanges {
            let r = match.range(at: i)
            if r.location != NSNotFound, let swiftRange = Range(r, in: text) {
                groups.append(String(text[swiftRange]))
            } else {
                groups.append("")
            }
        }
        return groups
    }
}

struct CloudSubtitleCandidate: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    let fileExtension: String
    let sourceKind: MediaSourceKind
    let accountID: UUID?
    let directURL: URL?
    let headers: [String: String]
    let embySubtitleStreamIndex: Int?
    let mediaSourceId: String?
    let itemId: String?

    init(
        id: String,
        name: String,
        fileExtension: String,
        sourceKind: MediaSourceKind,
        accountID: UUID? = nil,
        directURL: URL? = nil,
        headers: [String: String] = [:],
        embySubtitleStreamIndex: Int? = nil,
        mediaSourceId: String? = nil,
        itemId: String? = nil
    ) {
        self.id = id
        self.name = name
        self.fileExtension = fileExtension.lowercased()
        self.sourceKind = sourceKind
        self.accountID = accountID
        self.directURL = directURL
        self.headers = headers
        self.embySubtitleStreamIndex = embySubtitleStreamIndex
        self.mediaSourceId = mediaSourceId
        self.itemId = itemId
    }
}

enum SubtitleTrackSource: Equatable, Hashable, Sendable {
    case embedded(optionIndex: Int, languageCode: String, displayName: String)
    case externalLocal(url: URL, displayName: String)
    case externalCloud(candidate: CloudSubtitleCandidate)
}

struct SubtitleTrackOption: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let displayName: String
    let detail: String
    let source: SubtitleTrackSource
}

enum SubtitleParser: Sendable {
    static func decodeText(
        from data: Data,
        preferredEncoding: SubtitleTextEncodingOption = .auto
    ) -> String {
        preferredEncoding.decode(data)
    }

    static func parse(
        data: Data,
        fileExtension: String,
        preferredEncoding: SubtitleTextEncodingOption = .auto
    ) -> [SubtitleCue] {
        let text = decodeText(from: data, preferredEncoding: preferredEncoding)
        return parse(text: text, fileExtension: fileExtension)
    }

    static func parse(text: String, fileExtension: String) -> [SubtitleCue] {
        let ext = fileExtension.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cues: [SubtitleCue]
        switch ext {
        case "vtt":
            cues = parseWebVTT(text)
        case "ass", "ssa":
            cues = parseASS(text)
        case "sub":
            cues = SubtitleExtraFormatParsers.parseSub(text)
        case "smi", "sami":
            cues = SubtitleExtraFormatParsers.parseSMI(text)
        case "lrc":
            cues = SubtitleExtraFormatParsers.parseLRC(text)
        case "sbv":
            cues = SubtitleExtraFormatParsers.parseSBV(text)
        case "ttml", "dfxp", "xml":
            cues = SubtitleExtraFormatParsers.parseTTML(text)
        default:
            if text.lstripWhitespace().hasPrefix("WEBVTT") {
                cues = parseWebVTT(text)
            } else if text.contains("[Events]") && text.contains("Dialogue:") {
                cues = parseASS(text)
            } else if text.localizedCaseInsensitiveContains("<SYNC") {
                cues = SubtitleExtraFormatParsers.parseSMI(text)
            } else if text.contains("-->") {
                cues = parseSRT(text)
            } else {
                let subTry = SubtitleExtraFormatParsers.parseSub(text)
                cues = subTry.isEmpty ? SubtitleExtraFormatParsers.parseLRC(text) : subTry
            }
        }
        return cues.sorted {
            if $0.startTime != $1.startTime {
                return $0.startTime < $1.startTime
            }
            return $0.endTime < $1.endTime
        }
    }

    static func activeCues(in cues: [SubtitleCue], at mediaTime: Double, offset: Double = 0) -> [SubtitleCue] {
        guard !cues.isEmpty, mediaTime.isFinite else { return [] }
        let queryTime = mediaTime + (offset.isFinite ? offset : 0)

        var low = 0
        var high = cues.count
        while low < high {
            let mid = (low + high) / 2
            if cues[mid].startTime <= queryTime {
                low = mid + 1
            } else {
                high = mid
            }
        }

        let upperBound = min(cues.count, low)
        let lookbackIdx = max(0, upperBound - 128)
        var active: [SubtitleCue] = []
        for idx in lookbackIdx..<upperBound {
            let cue = cues[idx]
            if cue.startTime <= queryTime && queryTime <= cue.endTime {
                active.append(cue)
            }
        }
        return active
    }

    static func parseSRT(_ raw: String) -> [SubtitleCue] {
        let normalized = normalizeLineEndings(raw)
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [SubtitleCue] = []
        var nextID = 0

        for block in blocks {
            let lines = block
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard !lines.isEmpty else { continue }

            guard let timeLineIndex = lines.firstIndex(where: { $0.contains("-->") }) else {
                continue
            }
            let timeLine = lines[timeLineIndex]
            let parts = timeLine.components(separatedBy: "-->")
            guard parts.count >= 2,
                  let start = parseTimestamp(parts[0]),
                  let end = parseTimestamp(parts[1]),
                  end > start else {
                continue
            }

            let bodyLines = lines[(timeLineIndex + 1)...]
            let cleanedText = cleanFormattedText(bodyLines.joined(separator: "\n"))
            guard !cleanedText.isEmpty else { continue }

            cues.append(SubtitleCue(id: nextID, startTime: start, endTime: end, text: cleanedText))
            nextID += 1
        }
        return cues
    }

    static func parseWebVTT(_ raw: String) -> [SubtitleCue] {
        let normalized = normalizeLineEndings(raw)
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [SubtitleCue] = []
        var nextID = 0

        for block in blocks {
            let lines = block
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { String($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            guard let first = lines.first else { continue }
            if first.hasPrefix("WEBVTT") || first.hasPrefix("NOTE") || first.hasPrefix("STYLE") || first.hasPrefix("REGION") {
                continue
            }

            guard let timeLineIndex = lines.firstIndex(where: { $0.contains("-->") }) else {
                continue
            }
            let timeLine = lines[timeLineIndex]
            let parts = timeLine.components(separatedBy: "-->")
            guard parts.count >= 2,
                  let start = parseTimestamp(parts[0]),
                  let end = parseTimestamp(parts[1]),
                  end > start else {
                continue
            }

            let bodyLines = lines[(timeLineIndex + 1)...]
            let cleanedText = cleanFormattedText(bodyLines.joined(separator: "\n"))
            guard !cleanedText.isEmpty else { continue }

            cues.append(SubtitleCue(id: nextID, startTime: start, endTime: end, text: cleanedText))
            nextID += 1
        }
        return cues
    }

    static func parseASS(_ raw: String) -> [SubtitleCue] {
        let normalized = normalizeLineEndings(raw)
        let lines = normalized.components(separatedBy: "\n")
        var inEvents = false
        var startIdx = 1
        var endIdx = 2
        var textIdx = 9
        var columnCount = 10
        var cues: [SubtitleCue] = []
        var nextID = 0

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("[") && line.hasSuffix("]") {
                inEvents = (line.caseInsensitiveCompare("[Events]") == .orderedSame)
                continue
            }

            if !inEvents && !line.hasPrefix("Dialogue:") {
                continue
            }

            if line.lowercased().hasPrefix("format:") {
                let spec = line.dropFirst("format:".count)
                let cols = spec.split(separator: ",").map {
                    $0.trimmingCharacters(in: .whitespaces).lowercased()
                }
                if let s = cols.firstIndex(of: "start") { startIdx = s }
                if let e = cols.firstIndex(of: "end") { endIdx = e }
                if let t = cols.firstIndex(of: "text") { textIdx = t }
                columnCount = max(cols.count, textIdx + 1)
                continue
            }

            guard line.lowercased().hasPrefix("dialogue:") else { continue }
            let payload = String(line.dropFirst("dialogue:".count)).trimmingCharacters(in: .whitespaces)
            let fields = splitASSFields(payload, expectedColumns: columnCount)
            guard startIdx < fields.count,
                  endIdx < fields.count,
                  textIdx < fields.count else {
                continue
            }
            guard let start = parseTimestamp(fields[startIdx]),
                  let end = parseTimestamp(fields[endIdx]),
                  end > start else {
                continue
            }

            let textField = fields[textIdx]
                .replacingOccurrences(of: "\\N", with: "\n")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\h", with: " ")
            let cleaned = cleanFormattedText(textField)
            guard !cleaned.isEmpty else { continue }

            cues.append(SubtitleCue(id: nextID, startTime: start, endTime: end, text: cleaned))
            nextID += 1
        }
        return cues
    }

    static func parseTimestamp(_ raw: String) -> Double? {
        let token = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init) ?? ""
        guard !token.isEmpty else { return nil }

        let normalized = token.replacingOccurrences(of: ",", with: ".")
        let colonParts = normalized.split(separator: ":").map(String.init)
        guard colonParts.count == 2 || colonParts.count == 3 else { return nil }

        let hours: Double
        let minutes: Double
        let secondsStr: String
        if colonParts.count == 3 {
            guard let h = Double(colonParts[0]), let m = Double(colonParts[1]) else { return nil }
            hours = h
            minutes = m
            secondsStr = colonParts[2]
        } else {
            hours = 0
            guard let m = Double(colonParts[0]) else { return nil }
            minutes = m
            secondsStr = colonParts[1]
        }

        let secParts = secondsStr.split(separator: ".", maxSplits: 1).map(String.init)
        guard let wholeSec = Double(secParts[0]) else { return nil }
        var fracSec = 0.0
        if secParts.count == 2 {
            let fracRaw = secParts[1]
            if let fracVal = Double(fracRaw), !fracRaw.isEmpty {
                let denom = pow(10.0, Double(fracRaw.count))
                fracSec = fracVal / denom
            }
        }
        return hours * 3600.0 + minutes * 60.0 + wholeSec + fracSec
    }

    private static func splitASSFields(_ payload: String, expectedColumns: Int) -> [String] {
        guard expectedColumns > 1 else { return [payload] }
        var fields: [String] = []
        fields.reserveCapacity(expectedColumns)
        var currentIndex = payload.startIndex

        for _ in 0..<(expectedColumns - 1) {
            if let commaIndex = payload[currentIndex...].firstIndex(of: ",") {
                fields.append(String(payload[currentIndex..<commaIndex]).trimmingCharacters(in: .whitespaces))
                currentIndex = payload.index(after: commaIndex)
            } else {
                break
            }
        }
        fields.append(String(payload[currentIndex...]).trimmingCharacters(in: .whitespaces))
        return fields
    }

    private static func normalizeLineEndings(_ input: String) -> String {
        stripLeadingBOM(input)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func stripLeadingBOM(_ text: String) -> String {
        text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    static func cleanFormattedText(_ text: String) -> String {
        var result = SubtitleExtraFormatParsers.stripASSVectorDrawings(text)
        // 移除 ASS 覆盖标签 {\pos(...)} 等与 VTT/HTML 标签 <i>, <c.color>
        result = result.replacingOccurrences(
            of: "\\{[^}\\n]*\\}",
            with: "",
            options: .regularExpression
        )
        result = result.replacingOccurrences(
            of: "<[^>]+>",
            with: "",
            options: .regularExpression
        )
        result = result
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "\u{FFFD}", with: "")
        let lines = result
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }

    /// 解析 FFmpeg 解码输出的 ASS 事件行（兼容 `Dialogue:` 9 前导逗号与 `ReadOrder` 8 前导逗号格式）
    static func extractFFmpegASSDialogueText(_ raw: String) -> String {
        var work = raw
        var hadDialoguePrefix = false
        if let range = work.range(of: "Dialogue:", options: [.caseInsensitive]) {
            work = String(work[range.upperBound...])
            hadDialoguePrefix = true
        }
        let requiredCommas = hadDialoguePrefix ? 9 : 8
        var idx = work.startIndex
        var commaCount = 0
        while idx < work.endIndex && commaCount < requiredCommas {
            if work[idx] == "," { commaCount += 1 }
            idx = work.index(after: idx)
        }
        let payload = commaCount >= requiredCommas ? String(work[idx...]) : work
        let normalized = payload
            .replacingOccurrences(of: "\\N", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\h", with: " ")
        return cleanFormattedText(normalized)
    }
}

private extension String {
    func lstripWhitespace() -> String {
        var idx = startIndex
        while idx < endIndex && self[idx].isWhitespace {
            idx = index(after: idx)
        }
        return String(self[idx...])
    }
}
