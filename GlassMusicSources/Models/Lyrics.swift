import Foundation

// MARK: - Synced lyrics (LRC)

struct LyricLine: Identifiable, Hashable, Sendable {
    var id: Int { index }
    let index: Int
    let time: TimeInterval
    let text: String
    var translation: String?

    init(index: Int, time: TimeInterval, text: String, translation: String? = nil) {
        self.index = index
        self.time = time
        self.text = text
        self.translation = translation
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

        for rawLine in lrc.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            // [offset:+123] / [offset:-500]
            if line.lowercased().hasPrefix("[offset:") {
                let inner = line.dropFirst("[offset:".count).dropLast()
                if let ms = Double(inner) {
                    offsetSeconds = ms / 1000
                }
                continue
            }
            // Skip metadata tags like [ti:...], [ar:...], [al:...], [by:...]
            if line.hasPrefix("[ti:") || line.hasPrefix("[ar:") || line.hasPrefix("[al:")
                || line.hasPrefix("[by:") || line.hasPrefix("[length:") {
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
        return parsed.enumerated().map { LyricLine(index: $0.offset, time: $0.element.0, text: $0.element.1) }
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
