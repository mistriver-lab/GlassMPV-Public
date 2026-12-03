import Foundation
import UIKit

struct FFmpegSubtitleBitmapFrame: Equatable, Sendable {
    let rgbaData: Data
    let width: Int
    let height: Int
    let x: Int
    let y: Int
    let canvasWidth: Int
    let canvasHeight: Int
    let startTime: Double
    let expiresAt: Double

    var isClearCommand: Bool {
        width <= 0 || height <= 0 || rgbaData.isEmpty
    }

    static func clearMarker(atPTS pts: Double) -> FFmpegSubtitleBitmapFrame {
        FFmpegSubtitleBitmapFrame(
            rgbaData: Data(),
            width: 0,
            height: 0,
            x: 0,
            y: 0,
            canvasWidth: 1920,
            canvasHeight: 1080,
            startTime: pts,
            expiresAt: pts
        )
    }

    func trimmedExpires(at clearPTS: Double) -> FFmpegSubtitleBitmapFrame {
        guard startTime <= clearPTS, expiresAt > clearPTS else { return self }
        return FFmpegSubtitleBitmapFrame(
            rgbaData: rgbaData, width: width, height: height, x: x, y: y,
            canvasWidth: canvasWidth, canvasHeight: canvasHeight,
            startTime: startTime, expiresAt: max(startTime + 0.05, clearPTS)
        )
    }

    func makeUIImage() -> UIImage? {
        guard width > 0, height > 0,
              let provider = CGDataProvider(data: rgbaData as CFData),
              let cg = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return nil
        }
        return UIImage(cgImage: cg)
    }
}

enum SubtitleExtraFormatParsers: Sendable {
    /// 剔除 ASS/SSA 中的 `\p1`~`\p9` 矢量绘图命令段落，防止屏幕直接印出 `m 0 0 l 1920 0 ...` 几何坐标文字
    static func stripASSVectorDrawings(_ raw: String) -> String {
        guard raw.contains("\\p") else { return raw }
        var output = ""
        var cursor = raw.startIndex
        var drawingDepth = 0

        while cursor < raw.endIndex {
            if raw[cursor] == "{", let closeIdx = raw[cursor...].firstIndex(of: "}") {
                let tagContent = String(raw[raw.index(after: cursor)..<closeIdx])
                let nextIdx = raw.index(after: closeIdx)
                let updatedLevel = parseVectorDrawLevel(in: tagContent)
                if let level = updatedLevel {
                    if drawingDepth == 0 {
                        output.append(contentsOf: raw[cursor...closeIdx])
                    }
                    drawingDepth = level
                } else if drawingDepth == 0 {
                    output.append(contentsOf: raw[cursor...closeIdx])
                }
                cursor = nextIdx
                continue
            }
            let nextBrace = raw[cursor...].firstIndex(of: "{") ?? raw.endIndex
            if drawingDepth == 0 {
                output.append(contentsOf: raw[cursor..<nextBrace])
            }
            cursor = nextBrace
        }
        return output
    }

    private static func parseVectorDrawLevel(in tagContent: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: "\\\\p([0-9]+)") else { return nil }
        let nsRange = NSRange(tagContent.startIndex..<tagContent.endIndex, in: tagContent)
        let matches = regex.matches(in: tagContent, range: nsRange)
        guard let last = matches.last,
              let numRange = Range(last.range(at: 1), in: tagContent),
              let val = Int(tagContent[numRange]) else {
            return nil
        }
        // 注意区分 \pos / \pbo / \ph 等标签：regexp 仅匹配紧跟数字的 \p0 / \p1 / \p2
        return val
    }

    static func parseSub(_ raw: String, defaultFPS: Double = 23.976) -> [SubtitleCue] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var cues: [SubtitleCue] = []
        var nextID = 0

        // 1) MicroDVD: {startFrame}{endFrame}text1|text2
        let microPattern = "^\\{(\\d+)\\}\\{(\\d+)\\}(.+)$"
        let microRegex = try? NSRegularExpression(pattern: microPattern)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, let microRegex else { continue }
            let nsRange = NSRange(line.startIndex..<line.endIndex, in: line)
            if let match = microRegex.firstMatch(in: line, range: nsRange),
               let r1 = Range(match.range(at: 1), in: line),
               let r2 = Range(match.range(at: 2), in: line),
               let r3 = Range(match.range(at: 3), in: line),
               let startFrame = Double(line[r1]),
               let endFrame = Double(line[r2]),
               endFrame > startFrame {
                let start = startFrame / defaultFPS
                let end = endFrame / defaultFPS
                let body = String(line[r3]).replacingOccurrences(of: "|", with: "\n")
                let cleaned = SubtitleParser.cleanFormattedText(body)
                if !cleaned.isEmpty {
                    cues.append(SubtitleCue(id: nextID, startTime: start, endTime: end, text: cleaned))
                    nextID += 1
                }
            }
        }
        if !cues.isEmpty {
            return cues
        }

        // 2) SubViewer (.sub): HH:MM:SS.xx,HH:MM:SS.xx followed by body lines
        let blocks = normalized.components(separatedBy: "\n\n")
        for block in blocks {
            let blockLines = block.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            guard blockLines.count >= 2 else { continue }
            let parts = blockLines[0].components(separatedBy: ",")
            guard parts.count == 2,
                  let start = SubtitleParser.parseTimestamp(parts[0]),
                  let end = SubtitleParser.parseTimestamp(parts[1]),
                  end > start else { continue }
            let body = blockLines[1...].joined(separator: "\n").replacingOccurrences(of: "[br]", with: "\n", options: .caseInsensitive)
            let cleaned = SubtitleParser.cleanFormattedText(body)
            if !cleaned.isEmpty {
                cues.append(SubtitleCue(id: nextID, startTime: start, endTime: end, text: cleaned))
                nextID += 1
            }
        }
        return cues
    }

    static func parseSBV(_ raw: String) -> [SubtitleCue] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let blocks = normalized.components(separatedBy: "\n\n")
        var cues: [SubtitleCue] = []
        var nextID = 0
        for block in blocks {
            let lines = block.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            guard lines.count >= 2 else { continue }
            let parts = lines[0].components(separatedBy: ",")
            guard parts.count == 2,
                  let start = SubtitleParser.parseTimestamp(parts[0]),
                  let end = SubtitleParser.parseTimestamp(parts[1]),
                  end > start else { continue }
            let cleaned = SubtitleParser.cleanFormattedText(lines[1...].joined(separator: "\n"))
            if !cleaned.isEmpty {
                cues.append(SubtitleCue(id: nextID, startTime: start, endTime: end, text: cleaned))
                nextID += 1
            }
        }
        return cues
    }

    static func parseSMI(_ raw: String) -> [SubtitleCue] {
        guard let regex = try? NSRegularExpression(
            pattern: "<SYNC\\b[^>]*Start\\s*=\\s*(\\d+)[^>]*>([\\s\\S]*?)(?=<SYNC\\b|</BODY>|</SAMI>|$)",
            options: [.caseInsensitive]
        ) else { return [] }
        let nsRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        let matches = regex.matches(in: raw, range: nsRange)
        var entries: [(time: Double, text: String)] = []
        for match in matches {
            guard let rTime = Range(match.range(at: 1), in: raw),
                  let rBody = Range(match.range(at: 2), in: raw),
                  let ms = Double(raw[rTime]) else { continue }
            let htmlBody = String(raw[rBody])
                .replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
            let cleaned = SubtitleParser.cleanFormattedText(htmlBody)
            entries.append((time: ms / 1000.0, text: cleaned))
        }
        var cues: [SubtitleCue] = []
        var nextID = 0
        for idx in 0..<entries.count {
            let item = entries[idx]
            guard !item.text.isEmpty else { continue }
            let nextTime = (idx + 1 < entries.count) ? max(item.time + 0.5, entries[idx + 1].time) : (item.time + 4.0)
            cues.append(SubtitleCue(id: nextID, startTime: item.time, endTime: min(nextTime, item.time + 12.0), text: item.text))
            nextID += 1
        }
        return cues
    }

    static func parseLRC(_ raw: String) -> [SubtitleCue] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        guard let tagRegex = try? NSRegularExpression(pattern: "\\[(\\d{1,3}:\\d{2}(?:[.:]\\d{1,3})?)\\]") else {
            return []
        }
        var entries: [(time: Double, text: String)] = []
        for line in normalized.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            let matches = tagRegex.matches(in: trimmed, range: nsRange)
            guard !matches.isEmpty else { continue }
            let body = tagRegex.stringByReplacingMatches(in: trimmed, range: nsRange, withTemplate: "")
            let cleaned = SubtitleParser.cleanFormattedText(body)
            guard !cleaned.isEmpty else { continue }
            for m in matches {
                if let r = Range(m.range(at: 1), in: trimmed),
                   let t = SubtitleParser.parseTimestamp(String(trimmed[r])) {
                    entries.append((time: t, text: cleaned))
                }
            }
        }
        entries.sort { $0.time < $1.time }
        var cues: [SubtitleCue] = []
        var nextID = 0
        for idx in 0..<entries.count {
            let item = entries[idx]
            let end = (idx + 1 < entries.count) ? max(item.time + 0.8, entries[idx + 1].time) : (item.time + 5.0)
            cues.append(SubtitleCue(id: nextID, startTime: item.time, endTime: min(end, item.time + 10.0), text: item.text))
            nextID += 1
        }
        return cues
    }

    static func parseTTML(_ raw: String) -> [SubtitleCue] {
        guard let regex = try? NSRegularExpression(
            pattern: "<p\\b[^>]*begin\\s*=\\s*[\"']([^\"']+)[\"'][^>]*end\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>([\\s\\S]*?)</p>",
            options: [.caseInsensitive]
        ) else { return [] }
        let nsRange = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        let matches = regex.matches(in: raw, range: nsRange)
        var cues: [SubtitleCue] = []
        var nextID = 0
        for match in matches {
            guard let rB = Range(match.range(at: 1), in: raw),
                  let rE = Range(match.range(at: 2), in: raw),
                  let rT = Range(match.range(at: 3), in: raw),
                  let start = parseTTMLTime(String(raw[rB])),
                  let end = parseTTMLTime(String(raw[rE])),
                  end > start else { continue }
            let body = String(raw[rT]).replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
            let cleaned = SubtitleParser.cleanFormattedText(body)
            if !cleaned.isEmpty {
                cues.append(SubtitleCue(id: nextID, startTime: start, endTime: end, text: cleaned))
                nextID += 1
            }
        }
        return cues
    }

    private static func parseTTMLTime(_ token: String) -> Double? {
        let s = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix("s"), let v = Double(s.dropLast()) {
            return v
        }
        return SubtitleParser.parseTimestamp(s)
    }
}
