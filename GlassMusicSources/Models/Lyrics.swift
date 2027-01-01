import Foundation

// MARK: - Synced lyrics (LRC + Enhanced LRC + NetEase YRC word-by-word)

struct LyricWord: Hashable, Sendable {
    let startTime: TimeInterval
    let duration: TimeInterval
    let text: String
}

struct LyricLine: Identifiable, Hashable, Sendable {
    var id: Int { index }
    let index: Int
    let time: TimeInterval
    let text: String
    var translation: String?
    var romanization: String?
    var backgroundText: String?
    var isDuetRight: Bool
    var words: [LyricWord]

    init(
        index: Int,
        time: TimeInterval,
        text: String,
        translation: String? = nil,
        romanization: String? = nil,
        backgroundText: String? = nil,
        isDuetRight: Bool = false,
        words: [LyricWord] = []
    ) {
        self.index = index
        self.time = time
        self.text = text
        self.translation = translation
        self.romanization = romanization
        self.backgroundText = backgroundText
        self.isDuetRight = isDuetRight
        self.words = words
    }
}

enum LyricParser {
    /// Parses `[mm:ss.xx]text` lines. Malformed lines are skipped, never fatal.
    /// Supports multiple timestamps on one line and an `[offset:+/-ms]` tag.
    static func parse(_ lrc: String?) -> [LyricLine] {
        guard let lrc, !lrc.isEmpty else { return [] }
        var offsetSeconds: TimeInterval = 0
        var parsed: [(TimeInterval, String)] = []
        let timestampPattern = #"\[(\d{1,2}):(\d{1,2})(?:[.:](\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: timestampPattern) else { return [] }

        let lines = lrc.components(separatedBy: .newlines)
        // First pass: locate [offset:+/-ms] anywhere in the file (even at the end).
        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("[offset:"), trimmed.hasSuffix("]") {
                let inner = trimmed.dropFirst("[offset:".count).dropLast().trimmingCharacters(in: .whitespaces)
                if let ms = Double(inner) {
                    offsetSeconds = ms / 1000
                }
            }
        }

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let lower = line.lowercased()
            if lower.hasPrefix("[offset:") {
                continue
            }
            // Skip metadata tags case-insensitively
            if lower.hasPrefix("[ti:") || lower.hasPrefix("[ar:") || lower.hasPrefix("[al:")
                || lower.hasPrefix("[by:") || lower.hasPrefix("[length:")
                || lower.hasPrefix("[au:") || lower.hasPrefix("[re:") || lower.hasPrefix("[ve:") {
                continue
            }
            let range = NSRange(line.startIndex..., in: line)
            let matches = regex.matches(in: line, range: range)
            guard !matches.isEmpty else { continue } // malformed / plain line: skip
            guard let last = matches.last else { continue }
            let textStart = line.index(line.startIndex, offsetBy: last.range.upperBound, limitedBy: line.endIndex) ?? line.endIndex
            let text = String(line[textStart...]).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            for match in matches {
                guard
                    let minRange = Range(match.range(at: 1), in: line),
                    let secRange = Range(match.range(at: 2), in: line),
                    let minutes = Double(line[minRange]),
                    let seconds = Double(line[secRange])
                else { continue }
                var fraction: Double = 0
                if match.range(at: 3).location != NSNotFound,
                   let fracRange = Range(match.range(at: 3), in: line),
                   let frac = Double(line[fracRange]) {
                    let digits = line[fracRange].count
                    fraction = frac / pow(10, Double(digits))
                }
                let time = minutes * 60 + seconds + fraction + offsetSeconds
                guard time >= 0 else { continue }
                parsed.append((time, text))
            }
        }
        parsed.sort { $0.0 < $1.0 }
        return parsed.enumerated().map { idx, item in
            let (cleanText, words) = extractEnhancedWords(from: item.1, lineStart: item.0, offsetSeconds: offsetSeconds)
            return LyricLine(index: idx, time: item.0, text: cleanText, words: words)
        }
    }

    /// Parses NetEase YRC word-by-word synced lyrics:
    /// `[lineStartMs,lineDurMs](wordStartMs,wordDurMs,0)字(wordStartMs,wordDurMs,0)字...`
    static func parseNetEaseYRC(_ yrc: String?) -> [LyricLine] {
        guard let yrc, !yrc.isEmpty else { return [] }
        let linePattern = #"^\[(\d+),(\d+)\](.+)$"#
        let wordPattern = #"\((\d+),(\d+),\d+\)([^\(]*)"#
        guard
            let lineRegex = try? NSRegularExpression(pattern: linePattern),
            let wordRegex = try? NSRegularExpression(pattern: wordPattern)
        else { return [] }

        var parsed: [(TimeInterval, String, [LyricWord])] = []
        for rawLine in yrc.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("[") else { continue }
            let fullRange = NSRange(line.startIndex..., in: line)
            guard let lineMatch = lineRegex.firstMatch(in: line, range: fullRange),
                  let startRange = Range(lineMatch.range(at: 1), in: line),
                  let bodyRange = Range(lineMatch.range(at: 3), in: line),
                  let lineStartMs = Double(line[startRange])
            else { continue }

            let body = String(line[bodyRange])
            let bodyNSRange = NSRange(body.startIndex..., in: body)
            let wordMatches = wordRegex.matches(in: body, range: bodyNSRange)
            guard !wordMatches.isEmpty else { continue }

            var words: [LyricWord] = []
            var assembled = ""
            for wm in wordMatches {
                guard
                    let wsRange = Range(wm.range(at: 1), in: body),
                    let wdRange = Range(wm.range(at: 2), in: body),
                    let wtRange = Range(wm.range(at: 3), in: body),
                    let wsMs = Double(body[wsRange]),
                    let wdMs = Double(body[wdRange])
                else { continue }
                let token = String(body[wtRange])
                guard !token.isEmpty else { continue }
                words.append(LyricWord(
                    startTime: wsMs / 1000.0,
                    duration: max(wdMs / 1000.0, 0.05),
                    text: token
                ))
                assembled += token
            }
            let trimmedText = assembled.trimmingCharacters(in: .whitespaces)
            guard !trimmedText.isEmpty else { continue }
            parsed.append((lineStartMs / 1000.0, trimmedText, words))
        }
        parsed.sort { $0.0 < $1.0 }
        return parsed.enumerated().map { idx, item in
            LyricLine(index: idx, time: item.0, text: item.1, words: item.2)
        }
    }

    /// Strips `<mm:ss.xx>` enhanced LRC word tags if present and extracts word timings.
    private static func extractEnhancedWords(from raw: String, lineStart: TimeInterval, offsetSeconds: TimeInterval = 0) -> (String, [LyricWord]) {
        guard raw.contains("<") else { return (raw, []) }
        let pattern = #"<(\d{1,2}):(\d{1,2})(?:[.:](\d{1,3}))?>([^<]*)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return (raw, []) }
        let range = NSRange(raw.startIndex..., in: raw)
        let matches = regex.matches(in: raw, range: range)
        guard !matches.isEmpty else { return (raw, []) }

        var rawTokens: [(TimeInterval, String)] = []
        var assembled = ""
        for m in matches {
            guard
                let minR = Range(m.range(at: 1), in: raw),
                let secR = Range(m.range(at: 2), in: raw),
                let txtR = Range(m.range(at: 4), in: raw),
                let mins = Double(raw[minR]),
                let secs = Double(raw[secR])
            else { continue }
            var frac: Double = 0
            if m.range(at: 3).location != NSNotFound,
               let fracR = Range(m.range(at: 3), in: raw),
               let f = Double(raw[fracR]) {
                frac = f / pow(10, Double(raw[fracR].count))
            }
            let token = String(raw[txtR])
            guard !token.isEmpty else { continue }
            rawTokens.append((max(0, mins * 60 + secs + frac + offsetSeconds), token))
            assembled += token
        }
        guard !rawTokens.isEmpty else { return (raw, []) }
        var words: [LyricWord] = []
        for i in rawTokens.indices {
            let start = max(rawTokens[i].0, lineStart)
            let nextStart = (i + 1 < rawTokens.count) ? rawTokens[i + 1].0 : (start + 0.45)
            words.append(LyricWord(startTime: start, duration: max(nextStart - start, 0.08), text: rawTokens[i].1))
        }
        let clean = assembled.trimmingCharacters(in: .whitespaces)
        return (clean.isEmpty ? raw : clean, words)
    }

    /// Plain (unsynced) lyrics -> one line per row, time = -1 (never auto-highlighted).
    static func parsePlain(_ text: String?) -> [LyricLine] {
        guard let text, !text.isEmpty else { return [] }
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.enumerated().map { LyricLine(index: $0.offset, time: -1, text: $0.element) }
    }

    /// Parses AMLL / Apple Music TTML word-timed XML lyrics (`<p begin="..." end="...">`
    /// with nested `<span begin="..." end="...">` syllables and `ttm:role="x-translation"`).
    /// Malformed or unsupported XML returns an empty array cleanly without throwing.
    static func parseTTML(_ xml: String?) -> [LyricLine] {
        guard let xml, !xml.isEmpty, let data = xml.data(using: .utf8) else { return [] }
        let delegate = TTMLParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return [] }
        return delegate.buildLines()
    }

    /// Parses TTML timestamp strings: `hh:mm:ss.fff`, `mm:ss.fff`, `ss.fff`, `12.5s`, `12500ms`.
    static func parseTTMLTimestamp(_ raw: String?) -> TimeInterval? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasSuffix("ms"), let val = Double(s.dropLast(2)) {
            return val >= 0 ? val / 1000.0 : nil
        }
        if s.hasSuffix("s"), !s.contains(":"), let val = Double(s.dropLast()) {
            return val >= 0 ? val : nil
        }
        let parts = s.split(separator: ":")
        switch parts.count {
        case 1:
            guard let sec = Double(parts[0]), sec >= 0 else { return nil }
            return sec
        case 2:
            guard let min = Double(parts[0]), let sec = Double(parts[1]), min >= 0, sec >= 0 else { return nil }
            return min * 60.0 + sec
        case 3:
            guard let hr = Double(parts[0]), let min = Double(parts[1]), let sec = Double(parts[2]),
                  hr >= 0, min >= 0, sec >= 0 else { return nil }
            return hr * 3600.0 + min * 60.0 + sec
        default:
            return nil
        }
    }

    /// Strips opening credit/metadata lines (作词/作曲/编曲/制作人/版权声明 etc.) from synced lyrics
    /// so the user sees clean song lyrics immediately, matching Coda's lyric sanitation.
    static func stripMetadataCredits(_ lines: [LyricLine]) -> [LyricLine] {
        guard lines.count > 3 else { return lines }
        var startIdx = 0
        let maxInspect = min(lines.count - 1, 8)
        while startIdx < maxInspect {
            let line = lines[startIdx]
            // Only strip opening credits within the first 28s of the track.
            guard line.time >= 0, line.time <= 28.0 else { break }
            if isMetadataCreditLine(line.text) {
                startIdx += 1
            } else {
                break
            }
        }
        guard startIdx > 0, startIdx < lines.count else { return lines }
        return lines[startIdx...].enumerated().map { idx, item in
            LyricLine(
                index: idx,
                time: item.time,
                text: item.text,
                translation: item.translation,
                romanization: item.romanization,
                backgroundText: item.backgroundText,
                isDuetRight: item.isDuetRight,
                words: item.words
            )
        }
    }

    static func isMetadataCreditLine(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return false }
        let lower = trimmed.lowercased()
        let exactNoise = [
            "纯音乐，请欣赏",
            "此歌曲为没有填词的纯音乐",
            "该歌曲为没有填词的纯音乐",
            "腾讯音乐享有本翻译作品的著作权",
            "版权所有",
        ]
        if exactNoise.contains(where: { lower.contains($0) }) {
            return true
        }
        let creditKeys = [
            "作词", "作曲", "编曲", "词", "曲", "填词", "谱曲",
            "制作人", "制作", "监制", "混音", "母带", "录音", "和声", "吉他", "贝斯", "鼓", "弦乐",
            "统筹", "策划", "出品", "发行", "演唱", "原唱", "翻唱", "企划", "op", "sp",
            "lyrics by", "composed by", "arranged by", "produced by", "written by", "mixed by",
        ]
        let separators = ["：", ":", " - ", " – ", " — ", "/"]
        for sep in separators {
            if let range = lower.range(of: sep) {
                let prefix = lower[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                if !prefix.isEmpty, prefix.count <= 14,
                   creditKeys.contains(where: { prefix == $0 || prefix.hasPrefix($0) }) {
                    return true
                }
            }
        }
        return false
    }

    /// Index of the line active at `time`, or nil when there are no timed lines.
    static func lineIndex(at time: TimeInterval, in lines: [LyricLine]) -> Int? {
        guard !lines.isEmpty, lines[0].time >= 0 else { return nil }
        var result: Int? = nil
        for line in lines where line.time <= time {
            result = line.index
        }
        return result
    }
}

// MARK: - LRCLIB response (all Optional — the service may omit any field)

struct LRCLIBResponse: Decodable {
    var syncedLyrics: String?
    var plainLyrics: String?
    var trackName: String?
    var artistName: String?
    var duration: Double?

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        syncedLyrics = try c.decodeIfPresent(String.self, forKey: .syncedLyrics)
        plainLyrics = try c.decodeIfPresent(String.self, forKey: .plainLyrics)
        trackName = try c.decodeIfPresent(String.self, forKey: .trackName)
        artistName = try c.decodeIfPresent(String.self, forKey: .artistName)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration)
    }

    enum CodingKeys: String, CodingKey {
        case syncedLyrics = "syncedLyrics"
        case plainLyrics = "plainLyrics"
        case trackName = "trackName"
        case artistName = "artistName"
        case duration = "duration"
    }
}

// MARK: - Clean-room TTML XML Parser Delegate

private final class TTMLParserDelegate: NSObject, XMLParserDelegate {
    private struct PendingLine {
        var startTime: TimeInterval
        var endTime: TimeInterval?
        var agent: String?
        var directText: String = ""
        var words: [LyricWord] = []
        var translation: String?
        var romanization: String?
        var backgroundText: String?
    }

    private struct ActiveSpan {
        enum Role {
            case word(start: TimeInterval, end: TimeInterval?)
            case translation
            case romanization
            case background
            case ignored
        }
        let role: Role
        var buffer: String = ""
    }

    private var lines: [PendingLine] = []
    private var currentLine: PendingLine?
    private var spanStack: [ActiveSpan] = []

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let localName = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        if localName == "p" {
            let begin = LyricParser.parseTTMLTimestamp(attributeDict["begin"])
            let end = LyricParser.parseTTMLTimestamp(attributeDict["end"])
            let agent = (attributeDict["ttm:agent"] ?? attributeDict["agent"])?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let begin {
                currentLine = PendingLine(startTime: begin, endTime: end, agent: agent?.isEmpty == true ? nil : agent)
                spanStack.removeAll(keepingCapacity: true)
            }
            return
        }

        guard currentLine != nil, localName == "span" else { return }
        let roleAttr = (attributeDict["ttm:role"] ?? attributeDict["role"] ?? "").lowercased()
        if roleAttr == "x-translation" {
            spanStack.append(ActiveSpan(role: .translation))
        } else if roleAttr == "x-roman" {
            spanStack.append(ActiveSpan(role: .romanization))
        } else if roleAttr == "x-bg" {
            spanStack.append(ActiveSpan(role: .background))
        } else if spanStack.contains(where: { if case .background = $0.role { return true }; return false }) {
            // Nested word spans inside an `x-bg` container belong to the background vocal text.
            spanStack.append(ActiveSpan(role: .background))
        } else if let begin = LyricParser.parseTTMLTimestamp(attributeDict["begin"]) {
            let end = LyricParser.parseTTMLTimestamp(attributeDict["end"])
            spanStack.append(ActiveSpan(role: .word(start: begin, end: end)))
        } else {
            spanStack.append(ActiveSpan(role: .ignored))
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard currentLine != nil else { return }
        if !spanStack.isEmpty {
            // Preserve whitespace inside word/translation/roman/bg spans unless inside an ignored parent span.
            if spanStack.contains(where: { if case .ignored = $0.role { return true }; return false }) {
                return
            }
            spanStack[spanStack.count - 1].buffer += string
        } else {
            // Preserve inline spaces between sibling word `<span>` elements (e.g. English lyrics)
            // while ignoring XML pretty-print newlines/indentation.
            if var line = currentLine,
               let lastIdx = line.words.indices.last,
               !string.contains("\n"), !string.contains("\r"),
               string.contains(" "),
               !line.words[lastIdx].text.hasSuffix(" ") {
                let lastWord = line.words[lastIdx]
                line.words[lastIdx] = LyricWord(
                    startTime: lastWord.startTime,
                    duration: lastWord.duration,
                    text: lastWord.text + " "
                )
                line.directText += string
                currentLine = line
            } else {
                currentLine?.directText += string
            }
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let localName = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
        if localName == "span", let finished = spanStack.popLast() {
            guard var line = currentLine else { return }
            switch finished.role {
            case let .word(start, end):
                if !finished.buffer.isEmpty {
                    let dur: TimeInterval
                    if let end, end > start {
                        dur = max(end - start, 0.05)
                    } else if let lineEnd = line.endTime, lineEnd > start {
                        dur = max(lineEnd - start, 0.05)
                    } else {
                        dur = 0.35
                    }
                    line.words.append(LyricWord(startTime: start, duration: dur, text: finished.buffer))
                }
            case .translation:
                let cleaned = finished.buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    if let existing = line.translation, !existing.isEmpty {
                        line.translation = existing + " " + cleaned
                    } else {
                        line.translation = cleaned
                    }
                }
            case .romanization:
                let cleaned = finished.buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    if let existing = line.romanization, !existing.isEmpty {
                        line.romanization = existing + " " + cleaned
                    } else {
                        line.romanization = cleaned
                    }
                }
            case .background:
                let chunk = finished.buffer
                if !spanStack.isEmpty, case .background = spanStack[spanStack.count - 1].role {
                    spanStack[spanStack.count - 1].buffer += chunk
                } else {
                    let cleaned = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        if let existing = line.backgroundText, !existing.isEmpty {
                            line.backgroundText = existing + " " + cleaned
                        } else {
                            line.backgroundText = cleaned
                        }
                    }
                }
            case .ignored:
                break
            }
            currentLine = line
            return
        }

        if localName == "p", let finishedLine = currentLine {
            currentLine = nil
            spanStack.removeAll(keepingCapacity: true)
            lines.append(finishedLine)
        }
    }

    func buildLines() -> [LyricLine] {
        let sorted = lines.sorted { $0.startTime < $1.startTime }
        // Determine primary vocal agent so secondary duet agents align to trailing edge (Apple Music / Coda).
        let primaryAgent = sorted.compactMap(\.agent).first
        let distinctAgents = Set(sorted.compactMap(\.agent))
        let hasDuet = distinctAgents.count >= 2

        var result: [LyricLine] = []
        for item in sorted {
            let text: String
            let normalizedWords: [LyricWord]
            if !item.words.isEmpty {
                let rawJoined = item.words.map(\.text).joined()
                text = rawJoined.trimmingCharacters(in: .whitespacesAndNewlines)
                normalizedWords = item.words
            } else {
                text = item.directText.trimmingCharacters(in: .whitespacesAndNewlines)
                normalizedWords = []
            }
            guard !text.isEmpty else { continue }
            let isDuetRight = hasDuet && item.agent != nil && item.agent != primaryAgent
            result.append(LyricLine(
                index: result.count,
                time: item.startTime,
                text: text,
                translation: item.translation,
                romanization: item.romanization,
                backgroundText: item.backgroundText,
                isDuetRight: isDuetRight,
                words: normalizedWords
            ))
        }
        return result
    }
}
