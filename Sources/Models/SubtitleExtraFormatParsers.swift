import CoreVideo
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
        guard startTime + 0.04 < clearPTS, expiresAt > clearPTS else { return self }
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

extension FFmpegSubtitleBitmapFrame {
    /// 将同一帧 `AVSubtitle` 内的多个 bitmap rect（常见于双行/双区 PGS）合成单个紧凑画框，防止只取末条丢字
    static func merged(_ frames: [FFmpegSubtitleBitmapFrame]) -> FFmpegSubtitleBitmapFrame? {
        guard let first = frames.first else { return nil }
        guard frames.count > 1 else { return first }
        let cw = frames.map(\.canvasWidth).max() ?? first.canvasWidth
        let ch = frames.map(\.canvasHeight).max() ?? first.canvasHeight
        let minX = frames.map(\.x).min() ?? first.x
        let minY = frames.map(\.y).min() ?? first.y
        let maxX = frames.map { $0.x + $0.width }.max() ?? (first.x + first.width)
        let maxY = frames.map { $0.y + $0.height }.max() ?? (first.y + first.height)
        let outW = max(1, maxX - minX)
        let outH = max(1, maxY - minY)
        guard outW <= 4096, outH <= 4096 else { return frames.last }
        var outRGBA = [UInt8](repeating: 0, count: outW * outH * 4)
        for frame in frames {
            let offX = frame.x - minX
            let offY = frame.y - minY
            frame.rgbaData.withUnsafeBytes { rawPtr in
                guard let src = rawPtr.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                for r in 0..<frame.height {
                    let dstRow = (offY + r) * outW * 4
                    let srcRow = r * frame.width * 4
                    for c in 0..<frame.width {
                        let sIdx = srcRow + c * 4
                        let sa = Int(src[sIdx + 3])
                        guard sa > 0 else { continue }
                        let dIdx = dstRow + (offX + c) * 4
                        if sa == 255 || outRGBA[dIdx + 3] == 0 {
                            outRGBA[dIdx] = src[sIdx]
                            outRGBA[dIdx + 1] = src[sIdx + 1]
                            outRGBA[dIdx + 2] = src[sIdx + 2]
                            outRGBA[dIdx + 3] = UInt8(sa)
                        } else {
                            let invA = 255 - sa
                            outRGBA[dIdx] = UInt8(min(255, (Int(outRGBA[dIdx]) * invA + Int(src[sIdx]) * sa) / 255))
                            outRGBA[dIdx + 1] = UInt8(min(255, (Int(outRGBA[dIdx + 1]) * invA + Int(src[sIdx + 1]) * sa) / 255))
                            outRGBA[dIdx + 2] = UInt8(min(255, (Int(outRGBA[dIdx + 2]) * invA + Int(src[sIdx + 2]) * sa) / 255))
                            outRGBA[dIdx + 3] = UInt8(min(255, sa + (Int(outRGBA[dIdx + 3]) * invA) / 255))
                        }
                    }
                }
            }
        }
        return FFmpegSubtitleBitmapFrame(
            rgbaData: Data(outRGBA),
            width: outW,
            height: outH,
            x: minX,
            y: minY,
            canvasWidth: cw,
            canvasHeight: ch,
            startTime: first.startTime,
            expiresAt: frames.map(\.expiresAt).max() ?? first.expiresAt
        )
    }
}

enum PiPColorSpaceTransfer: Sendable {
    enum TransferKind: Sendable {
        case sdr
        case pq2084
        case hlg
    }

    enum MatrixKind: Sendable {
        case bt601
        case bt709
        case bt2020
    }

    /// 预计算 sRGB[0..255] -> 280nit PQ [0..255] 信号查找表，兼顾小窗字幕明度与防 10000nit 泛光模糊
    static let pqSignalLUT: [Double] = (0..<256).map { idx in
        let srgb = Double(idx) / 255.0
        let linear = srgb <= 0.04045 ? (srgb / 12.92) : pow((srgb + 0.055) / 1.055, 2.2)
        let nitsNorm = max(0.0, linear * 0.028) // 280 nits / 10000 nits
        guard nitsNorm > 0 else { return 0.0 }
        let m1 = 2610.0 / 16384.0
        let m2 = (2523.0 / 4096.0) * 128.0
        let c1 = 3424.0 / 4096.0
        let c2 = (2413.0 / 4096.0) * 32.0
        let c3 = (2392.0 / 4096.0) * 32.0
        let lm1 = pow(nitsNorm, m1)
        return pow((c1 + c2 * lm1) / (1.0 + c3 * lm1), m2)
    }

    static let hlgSignalLUT: [Double] = (0..<256).map { idx in
        let srgb = Double(idx) / 255.0
        let linear = srgb <= 0.04045 ? (srgb / 12.92) : pow((srgb + 0.055) / 1.055, 2.2)
        let scene = max(0.0, linear * 0.45)
        if scene <= (1.0 / 12.0) {
            return sqrt(3.0 * scene)
        }
        let a = 0.17883277
        let b = 0.28466892
        let c = 0.55991073
        return min(1.0, a * log(12.0 * scene - b) + c)
    }

    static func transferLUT(for kind: TransferKind) -> [Double]? {
        switch kind {
        case .sdr: return nil
        case .pq2084: return pqSignalLUT
        case .hlg: return hlgSignalLUT
        }
    }

    static func resolveColorProfile(
        for buffer: CVPixelBuffer,
        is10Bit: Bool
    ) -> (TransferKind, MatrixKind) {
        let tfCF = CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil)
        let transfer: TransferKind
        if let tfCF {
            let tfStr = String(describing: tfCF)
            if tfStr.contains("2084") || tfStr.contains("PQ") {
                transfer = .pq2084
            } else if tfStr.contains("2100") || tfStr.contains("HLG") {
                transfer = .hlg
            } else {
                transfer = .sdr
            }
        } else {
            transfer = is10Bit ? .pq2084 : .sdr
        }

        let mtxCF = CVBufferCopyAttachment(buffer, kCVImageBufferYCbCrMatrixKey, nil)
        let matrix: MatrixKind
        if let mtxCF {
            let mStr = String(describing: mtxCF)
            if mStr.contains("2020") {
                matrix = .bt2020
            } else if mStr.contains("709") {
                matrix = .bt709
            } else {
                matrix = .bt601
            }
        } else {
            matrix = (transfer != .sdr) ? .bt2020 : .bt709
        }
        return (transfer, matrix)
    }

    static func normalizedSignals(
        rPM: Int, gPM: Int, bPM: Int, a: Int, lut: [Double]?
    ) -> (r: Double, g: Double, b: Double) {
        let rr = min(255, (rPM * 255 + (a >> 1)) / a)
        let gg = min(255, (gPM * 255 + (a >> 1)) / a)
        let bb = min(255, (bPM * 255 + (a >> 1)) / a)
        if let lut {
            return (lut[rr], lut[gg], lut[bb])
        }
        return (Double(rr) / 255.0, Double(gg) / 255.0, Double(bb) / 255.0)
    }

    static func ycbcrNormalized(
        r: Double, g: Double, b: Double, matrix: MatrixKind
    ) -> (y: Double, cb: Double, cr: Double) {
        let kr: Double
        let kb: Double
        switch matrix {
        case .bt2020: kr = 0.2627; kb = 0.0593
        case .bt709:  kr = 0.2126; kb = 0.0722
        case .bt601:  kr = 0.2990; kb = 0.1140
        }
        let kg = 1.0 - kr - kb
        let y = kr * r + kg * g + kb * b
        let cb = (b - y) / (2.0 * (1.0 - kb))
        let cr = (r - y) / (2.0 * (1.0 - kr))
        return (y, cb, cr)
    }

    static func convertRGBAToYCbCr8(
        rPM: Int, gPM: Int, bPM: Int, a: Int,
        isFullRange: Bool, lut: [Double]?, matrix: MatrixKind
    ) -> (y: Int, u: Int, v: Int) {
        let sig = normalizedSignals(rPM: rPM, gPM: gPM, bPM: bPM, a: a, lut: lut)
        let ycc = ycbcrNormalized(r: sig.r, g: sig.g, b: sig.b, matrix: matrix)
        let yScale = isFullRange ? 255.0 : 219.0
        let yBase = isFullRange ? 0.0 : 16.0
        let cScale = isFullRange ? 255.0 : 224.0
        return (
            y: max(0, min(255, Int((yBase + ycc.y * yScale).rounded()))),
            u: max(0, min(255, Int((128.0 + ycc.cb * cScale).rounded()))),
            v: max(0, min(255, Int((128.0 + ycc.cr * cScale).rounded())))
        )
    }

    static func convertRGBAToYCbCr10(
        rPM: Int, gPM: Int, bPM: Int, a: Int,
        isFullRange: Bool, lut: [Double]?, matrix: MatrixKind
    ) -> (y: Int, u: Int, v: Int) {
        let sig = normalizedSignals(rPM: rPM, gPM: gPM, bPM: bPM, a: a, lut: lut)
        let ycc = ycbcrNormalized(r: sig.r, g: sig.g, b: sig.b, matrix: matrix)
        let yScale = isFullRange ? 1023.0 : 876.0
        let yBase = isFullRange ? 0.0 : 64.0
        let cScale = isFullRange ? 1023.0 : 896.0
        return (
            y: max(0, min(1023, Int((yBase + ycc.y * yScale).rounded()))),
            u: max(0, min(1023, Int((512.0 + ycc.cb * cScale).rounded()))),
            v: max(0, min(1023, Int((512.0 + ycc.cr * cScale).rounded())))
        )
    }
}

/// FFmpeg 内封字幕 PTS 与显示时长解析策略（保证 pkt.pts 优先且防 zero-init / UINT32_MAX 误判）
enum FFmpegSubtitleTimingPolicy: Sendable {
    static func resolveTiming(
        subPTS: Int64,
        pktPTS: Int64,
        pktDTS: Int64,
        noPTSValue: Int64,
        timeBase: Double,
        avTimeBase: Double = 1_000_000.0,
        fallbackClockSeconds: Double,
        startDisplayTimeMs: UInt32,
        endDisplayTimeMs: UInt32,
        pktDuration: Int64,
        isBitmapCodec: Bool
    ) -> (basePTS: Double, startTime: Double, expiresAt: Double) {
        let basePTS: Double
        if pktPTS != noPTSValue {
            basePTS = Double(pktPTS) * timeBase
        } else if subPTS != noPTSValue && subPTS > 0 {
            basePTS = Double(subPTS) / avTimeBase
        } else if pktDTS != noPTSValue {
            basePTS = Double(pktDTS) * timeBase
        } else {
            basePTS = fallbackClockSeconds
        }
        let startOffset = Double(startDisplayTimeMs) / 1000.0
        let defaultDur = isBitmapCodec ? 15.0 : 4.5
        let pktDur = pktDuration > 0 ? max(0.5, Double(pktDuration) * timeBase) : defaultDur
        let startTime = max(0, basePTS + startOffset)
        let hasValidEndDisplay = endDisplayTimeMs > startDisplayTimeMs && endDisplayTimeMs < 600_000
        let endTime = hasValidEndDisplay
            ? (basePTS + Double(endDisplayTimeMs) / 1000.0)
            : (startTime + pktDur)
        let expiresAt = max(startTime + 0.35, endTime)
        return (basePTS: basePTS, startTime: startTime, expiresAt: expiresAt)
    }
}
