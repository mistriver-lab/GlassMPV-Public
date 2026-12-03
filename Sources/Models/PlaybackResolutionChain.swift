import Foundation

extension PlaybackHUDMetrics {
    static func resolveResolutionModeBadge(
        isInterpolationEnabled: Bool,
        backendLabel: String,
        qualityPipelineLabel: String
    ) -> String {
        let parsedQuality = parseQualityPipelineInfo(qualityPipelineLabel)
        guard isInterpolationEnabled else {
            if let q = parsedQuality, q.outDims != nil {
                return "原画→\(q.actor)"
            }
            return "原画直通"
        }
        let lower = backendLabel.lowercased()
        if lower.contains("gpu") {
            return "原画直采"
        }
        if let q = parsedQuality {
            if q.actor.contains("MetalFX+Anime4K") { return "降采→MetalFX+Anime4K" }
            if q.actor.contains("Bicubic+Anime4K") { return "降采→Bicubic+Anime4K" }
            if q.actor.contains("MetalFX") { return "降采→MetalFX" }
            if q.actor.contains("Bicubic") { return "降采→Bicubic" }
            if backendLabel.contains("+VTSR") { return "降采→VTSR" }
            if backendLabel.contains("+2×") { return "降采→ANE 2×" }
            if q.actor.contains("Anime4K") { return "降采→Anime4K" }
            if q.actor == "未超分直绘" { return "降采→未超分" }
        } else if backendLabel.contains("+VTSR") {
            return "降采→VTSR"
        } else if backendLabel.contains("+2×") {
            return "降采→ANE 2×"
        } else if lower.contains("lowlatency") || lower.contains("frc") {
            return "降采→未超分"
        }
        return resolveResolutionModeBadge(isInterpolationEnabled: isInterpolationEnabled, backendLabel: backendLabel)
    }

    static func resolveResolutionChainSummary(
        sourceWidth: Int,
        sourceHeight: Int,
        isInterpolationEnabled: Bool,
        backendLabel: String,
        qualityPipelineLabel: String,
        isSpatial2xActive: Bool = false
    ) -> String {
        guard sourceWidth > 0, sourceHeight > 0 else { return "" }
        let srcText = "\(sourceWidth)×\(sourceHeight)"
        let parsedQuality = parseQualityPipelineInfo(qualityPipelineLabel)

        if !isInterpolationEnabled {
            if let q = parsedQuality {
                let edr = q.isEDR ? "·EDR" : ""
                if let out = q.outDims {
                    return "原片 \(srcText) → \(q.actor) \(out.width)×\(out.height)\(edr)"
                }
                return "原片 \(srcText) → \(q.actor)\(edr)"
            }
            return "原片 \(srcText) → 原画直通"
        }

        var stages = ["原片 \(srcText)"]
        let lowerBackend = backendLabel.lowercased()
        let backendDims = extractDimensionPairs(from: backendLabel)
        let firstBackendDim = backendDims.first
        let vtsrDim: (width: Int, height: Int)? = backendLabel.contains("+VTSR") && backendDims.count >= 2
            ? backendDims[1]
            : nil
        let hasSpatial2x = isSpatial2xActive || backendLabel.contains("+2×")

        if lowerBackend.contains("gpu") {
            stages.append("原画直采(GPU光流)")
        } else if let b = firstBackendDim {
            let bText = "\(b.width)×\(b.height)"
            if b.width < sourceWidth || b.height < sourceHeight {
                stages.append("降采 \(bText)(ANE)")
            } else {
                stages.append("原画 \(bText)(ANE)")
            }
            if hasSpatial2x {
                stages.append("ANE 2×超分 \(b.width * 2)×\(b.height * 2)")
            }
            if let vtsr = vtsrDim {
                stages.append("Apple VTSR \(vtsr.width)×\(vtsr.height)")
            }
        } else if backendLabel.contains("准备中") {
            stages.append("ANE 准备中")
        }

        if let q = parsedQuality {
            let edr = q.isEDR ? "·EDR" : ""
            if let out = q.outDims {
                stages.append("\(q.actor) \(out.width)×\(out.height)\(edr)")
            } else if let inD = q.inDims {
                stages.append("\(q.actor) \(inD.width)×\(inD.height)\(edr)")
            } else {
                stages.append("\(q.actor)\(edr)")
            }
        } else if let b = firstBackendDim,
                  (b.width < sourceWidth || b.height < sourceHeight),
                  !hasSpatial2x,
                  vtsrDim == nil {
            stages.append("未超分直绘 \(b.width)×\(b.height)")
        }

        return stages.joined(separator: " → ")
    }

    private struct ParsedQualityPipeline {
        let actor: String
        let inDims: (width: Int, height: Int)?
        let outDims: (width: Int, height: Int)?
        let isEDR: Bool
    }

    private static func parseQualityPipelineInfo(_ raw: String) -> ParsedQualityPipeline? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "关闭" else { return nil }
        let isEDR = trimmed.contains("·EDR")
        let clean = trimmed.replacingOccurrences(of: "·EDR", with: "").trimmingCharacters(in: .whitespacesAndNewlines)

        let parts = clean.split(separator: "→", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let leftPart = parts[0]
        let rightPart = parts.count > 1 ? parts[1] : ""

        let leftDims = extractDimensionPairs(from: leftPart)
        let rightDims = extractDimensionPairs(from: rightPart)

        var rawActor = leftPart
        if let firstRange = firstDimensionRange(in: leftPart) {
            rawActor = String(leftPart[..<firstRange.lowerBound])
        }
        rawActor = rawActor.trimmingCharacters(in: .whitespacesAndNewlines)
        let actor = normalizeQualityActor(rawActor)
        return ParsedQualityPipeline(
            actor: actor.isEmpty ? clean : actor,
            inDims: leftDims.first,
            outDims: rightDims.first,
            isEDR: isEDR
        )
    }

    private static func normalizeQualityActor(_ raw: String) -> String {
        switch raw {
        case "原画高刷·MetalFX HDR", "MetalFX HDR直绘", "原画高刷·MetalFX", "MetalFX直绘":
            return "MetalFX"
        case "HDR超分直绘", "超分直绘":
            return "Bicubic超分"
        case "原画直绘", "原画高刷直绘", "原画高刷·超清直绘":
            return "未超分直绘"
        default:
            return raw
        }
    }

    private static func firstDimensionRange(in text: String) -> Range<String.Index>? {
        let chars = Array(text.unicodeScalars)
        var i = 0
        while i < chars.count {
            if chars[i].value >= 48 && chars[i].value <= 57 {
                let start = i
                var j = i
                while j < chars.count && chars[j].value >= 48 && chars[j].value <= 57 { j += 1 }
                if j < chars.count && (chars[j] == "×" || chars[j] == "x") {
                    var k = j + 1
                    while k < chars.count && chars[k].value >= 48 && chars[k].value <= 57 { k += 1 }
                    if k > j + 1 {
                        let startIdx = text.unicodeScalars.index(text.unicodeScalars.startIndex, offsetBy: start)
                        let endIdx = text.unicodeScalars.index(text.unicodeScalars.startIndex, offsetBy: k)
                        return startIdx..<endIdx
                    }
                }
                i = j
            } else {
                i += 1
            }
        }
        return nil
    }

    private static func extractDimensionPairs(from text: String) -> [(width: Int, height: Int)] {
        var results: [(width: Int, height: Int)] = []
        var searchStart = text.startIndex
        while searchStart < text.endIndex, let range = firstDimensionRange(in: String(text[searchStart...])) {
            let sub = String(text[searchStart...])
            let matchStr = String(sub[range])
            let sep: Character = matchStr.contains("×") ? "×" : "x"
            let comps = matchStr.split(separator: sep)
            if comps.count == 2, let w = Int(comps[0]), let h = Int(comps[1]), w > 0, h > 0 {
                results.append((w, h))
            }
            let offset = sub.distance(from: sub.startIndex, to: range.upperBound)
            searchStart = text.index(searchStart, offsetBy: offset)
        }
        return results
    }
}
