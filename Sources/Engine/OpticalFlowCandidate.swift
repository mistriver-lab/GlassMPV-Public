import Foundation

enum OpticalFlowBackendKind: String, Hashable, Sendable {
    case lowLatency = "LowLatency"
    case frameRateConversion = "FRC"
}

/// 单个分辨率 + 后端 + 插帧数上限组合候选
struct OpticalFlowCandidate: Hashable, Sendable {
    let backend: OpticalFlowBackendKind
    let width: Int
    let height: Int
    let spatial2x: Bool
    let maxInterpolatedFrames: Int
    let letterboxActiveWidth: Int?
    let letterboxActiveHeight: Int?

    init(
        backend: OpticalFlowBackendKind,
        width: Int,
        height: Int,
        spatial2x: Bool,
        maxInterpolatedFrames: Int = 1,
        letterboxActiveWidth: Int? = nil,
        letterboxActiveHeight: Int? = nil
    ) {
        self.backend = backend
        self.width = width
        self.height = height
        self.spatial2x = spatial2x
        self.maxInterpolatedFrames = max(1, maxInterpolatedFrames)
        self.letterboxActiveWidth = letterboxActiveWidth
        self.letterboxActiveHeight = letterboxActiveHeight
    }

    var isLetterboxPadded: Bool {
        guard let aw = letterboxActiveWidth, let ah = letterboxActiveHeight else { return false }
        return aw > 0 && ah > 0 && (aw < width || ah < height)
    }

    var displayLabel: String {
        let base: String
        if isLetterboxPadded, let aw = letterboxActiveWidth, let ah = letterboxActiveHeight {
            base = "\(backend.rawValue) \(aw)×\(ah)[LB\(height)]"
        } else {
            base = spatial2x
                ? "\(backend.rawValue) \(width)×\(height)+2×"
                : "\(backend.rawValue) \(width)×\(height)"
        }
        if maxInterpolatedFrames > 1 {
            return "\(base) [×\(maxInterpolatedFrames + 1)]"
        }
        return base
    }
}
