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
    var words: [LyricWord]

    init(
        index: Int,
        time: TimeInterval,
        text: String,
        translation: String? = nil,
        words: [LyricWord] = []
    ) {
        self.index = index
        self.time = time
        self.text = text
        self.translation = translation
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

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        syncedLyrics = try c.decodeIfPresent(String.self, forKey: .syncedLyrics)
        plainLyrics = try c.decodeIfPresent(String.self, forKey: .plainLyrics)
        trackName = try c.decodeIfPresent(String.self, forKey: .trackName)
        artistName = try c.decodeIfPresent(String.self, forKey: .artistName)
    }

    enum CodingKeys: String, CodingKey {
        case syncedLyrics = "syncedLyrics"
        case plainLyrics = "plainLyrics"
        case trackName = "trackName"
        case artistName = "artistName"
    }
}
