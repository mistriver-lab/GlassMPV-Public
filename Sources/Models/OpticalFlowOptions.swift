import Foundation

/// 补帧模式（纯 VideoToolbox ANE 硬件光流真补帧 / 原帧率硬解直通）
enum InterpolationMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case off = "关闭补帧"
    case vtOpticalFlow = "ANE 光流真补帧"

    var id: Self { self }

    var shortBadge: String {
        switch self {
        case .off: return "原帧率"
        case .vtOpticalFlow: return "光流补帧"
        }
    }
}

/// 远程高分片源（如 4K）补帧内核偏好：苹果 ANE 神经光流（零撕裂优先） vs 原生 4K GPU 金字塔光流（锐度优先）
enum InterpolationEnginePreference: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case aneNeural = "ane_neural"
    case gpu4KNative = "gpu_4k_native"

    var id: Self { self }

    var displayName: String {
        switch self {
        case .aneNeural: return "ANE 神经光流（零撕裂优先）"
        case .gpu4KNative: return "4K 原生 GPU 光流（锐度优先）"
        }
    }

    var shortBadge: String {
        switch self {
        case .aneNeural: return "ANE 神经"
        case .gpu4KNative: return "4K GPU"
        }
    }

    var detailDescription: String {
        switch self {
        case .aneNeural:
            return "优先调用 Apple ANE 神经网络插帧（1080p 推理 + MetalFX / EDR 直出），对人物非刚性动作、快摇镜与闪光灯零撕裂鲁棒性最高。"
        case .gpu4KNative:
            return "启用零降采样 4K 原画 GPU 光流（256×144 矢量场 + 逐块防撕裂零变形护栏），静态极细纹理最锐，剧烈运动/闪光局部瞬时回退稳帧。"
        }
    }
}

/// ANE 光流真补帧目标帧率档位
enum OpticalFlowTargetFPS: String, CaseIterable, Identifiable, Hashable, Sendable {
    case x2 = "2×"
    case fps60 = "60fps"
    case fps96 = "96fps"
    case fps120 = "120fps"

    var id: Self { self }

    var shortBadge: String { rawValue }

    var pillTitle: String {
        switch self {
        case .x2: return "2×"
        case .fps60: return "60"
        case .fps96: return "96"
        case .fps120: return "120"
        }
    }

    var targetFPSValue: Double? {
        switch self {
        case .x2: return nil
        case .fps60: return 60.0
        case .fps96: return 96.0
        case .fps120: return 120.0
        }
    }

    /// VideoToolbox 空间 2× 超分仅支持 2× 单相 [0.5]
    var allowsSpatial2x: Bool {
        self == .x2
    }

    var nextLowerTier: OpticalFlowTargetFPS? {
        switch self {
        case .fps120: return .fps96
        case .fps96: return .fps60
        case .fps60: return .x2
        case .x2: return nil
        }
    }

    func effectiveTargetFPS(sourceFPS: Double) -> Double {
        let safeSrc = (sourceFPS.isFinite && sourceFPS > 1.0) ? sourceFPS : 24.0
        guard let fixed = targetFPSValue else {
            return safeSrc * 2.0
        }
        if self == .fps96, (24.5...25.5).contains(safeSrc) {
            return safeSrc * 4.0
        }
        return max(safeSrc, fixed)
    }

    func maxInterpolatedFramesPerPair(sourceFPS: Double) -> Int {
        if self == .x2 {
            return 1
        }
        let safeSrc = (sourceFPS.isFinite && sourceFPS > 1.0) ? sourceFPS : 24.0
        let ratio = effectiveTargetFPS(sourceFPS: safeSrc) / safeSrc
        if ratio <= 1.05 {
            return 0
        }
        let nearest = Int(ratio.rounded())
        if nearest >= 2 && abs(ratio - Double(nearest)) <= 0.03 {
            return min(8, max(1, nearest - 1))
        }
        return min(8, max(1, Int(ceil(ratio))))
    }

    static func smartPresets(forSourceFPS sourceFPS: Double) -> [FrameRatePresetItem] {
        let safeSrc = (sourceFPS.isFinite && sourceFPS > 1.0) ? sourceFPS : 24.0
        let srcInt = max(1, Int(safeSrc.rounded()))
        var items: [FrameRatePresetItem] = [
            FrameRatePresetItem(target: nil, primaryTitle: "原画", subtitle: "\(srcInt)p 直通")
        ]

        if safeSrc < 27.0 {
            let x2FPS = Int((safeSrc * 2.0).rounded())
            items.append(FrameRatePresetItem(target: .x2, primaryTitle: "\(x2FPS) fps", subtitle: "2× 清晰省电"))
            items.append(FrameRatePresetItem(target: .fps60, primaryTitle: "60 fps", subtitle: "高清丝滑推荐"))
            items.append(FrameRatePresetItem(target: .fps96, primaryTitle: "96 fps", subtitle: "4× 高刷甜点"))
            items.append(FrameRatePresetItem(target: .fps120, primaryTitle: "120 fps", subtitle: "720p 极速高刷"))
        } else if safeSrc < 45.0 {
            let x2FPS = Int((safeSrc * 2.0).rounded())
            items.append(FrameRatePresetItem(target: .x2, primaryTitle: "\(x2FPS) fps", subtitle: "2× 清晰省电"))
            items.append(FrameRatePresetItem(target: .fps120, primaryTitle: "120 fps", subtitle: "4× 满血"))
        } else {
            items.append(FrameRatePresetItem(target: .fps120, primaryTitle: "120 fps", subtitle: "2× 满血"))
        }
        return items
    }

    static func activeCapsuleSummary(
        isOff: Bool,
        requested: OpticalFlowTargetFPS,
        effective: OpticalFlowTargetFPS,
        sourceFPS: Double,
        spatial2x: Bool
    ) -> (title: String, subtitle: String) {
        let safeSrc = (sourceFPS.isFinite && sourceFPS > 1.0) ? sourceFPS : 24.0
        let srcInt = max(1, Int(safeSrc.rounded()))
        guard !isOff else {
            return (title: "原画", subtitle: "\(srcInt)p")
        }
        if effective != requested {
            let effFPS = Int(effective.effectiveTargetFPS(sourceFPS: safeSrc).rounded())
            return (title: "\(requested.pillTitle)→\(effFPS)", subtitle: "自动稳帧")
        }
        let targetInt = Int(effective.effectiveTargetFPS(sourceFPS: safeSrc).rounded())
        let subtitle: String
        switch effective {
        case .x2:
            subtitle = spatial2x ? "2×+超分" : "2× 清晰"
        case .fps60:
            subtitle = "高清丝滑"
        case .fps96:
            subtitle = "高刷甜点"
        case .fps120:
            subtitle = "120Hz"
        }
        return (title: "\(targetInt) fps", subtitle: subtitle)
    }
}

/// 基于片源原生帧率生成的智能帧率选项
struct FrameRatePresetItem: Identifiable, Equatable, Sendable {
    let target: OpticalFlowTargetFPS?
    let primaryTitle: String
    let subtitle: String

    var id: String {
        target?.rawValue ?? "off"
    }
}
