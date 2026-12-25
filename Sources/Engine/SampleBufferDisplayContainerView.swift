import AVFoundation
import CoreMedia
import QuartzCore
import SwiftUI
import UIKit

final class SampleBufferDisplayContainerView: UIView {
    let displayLayer = AVSampleBufferDisplayLayer()
    let metalLayer = CAMetalLayer()
    let proMotionPulseLayer = CALayer()
    @MainActor private var proMotionToggle: Bool = false
    @MainActor private var updateLink: UIUpdateLink?
    @MainActor private var desiredProMotionActive: Bool = false
    @MainActor private var desiredProMotionRange: CAFrameRateRange = .default
    @MainActor var onProMotionTick: (@MainActor () -> Void)?
    @MainActor var onProMotionLinkStateChanged: (@MainActor () -> Void)?
    @MainActor var onLayoutBoundsChanged: (@MainActor () -> Void)?
    @MainActor var isProMotionLinkActive: Bool {
        updateLink?.isEnabled == true && window?.windowScene != nil
    }
    @MainActor private(set) var videoTransform: CGAffineTransform = .identity
    @MainActor private(set) var isMetalOverlayActive: Bool = false
    @MainActor private(set) var isMetalEDRActive: Bool = false
    @MainActor private(set) var hasSystemEDRMetadata: Bool = false
    @MainActor private var edrTransferMode: UInt32 = 0
    @MainActor private var edrMDCV: Data?
    @MainActor private var edrCLLI: Data?
    @MainActor private var metalMaxLongSide: CGFloat = 2560.0
    @MainActor private var hasPerformedLayoutOnce: Bool = false
    @MainActor private var lastLayoutBounds: CGRect = .zero
    @MainActor private var lastLayoutTransform: CGAffineTransform = .identity
    @MainActor private var lastLayoutScale: CGFloat = 0
    @MainActor private var lastLayoutMetalCap: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        displayLayer.videoGravity = .resizeAspect
        displayLayer.preferredDynamicRange = .high
        displayLayer.preventsDisplaySleepDuringVideoPlayback = true
        layer.addSublayer(displayLayer)

        metalLayer.device = MTLCreateSystemDefaultDevice()
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.maximumDrawableCount = 3
        metalLayer.presentsWithTransaction = false
        metalLayer.isOpaque = true
        metalLayer.contentsGravity = .resizeAspect
        metalLayer.backgroundColor = UIColor.black.cgColor
        metalLayer.isHidden = true
        metalLayer.zPosition = 5
        layer.addSublayer(metalLayer)

        // 2×2 活跃视口内微扰层：每 VSync 仅提交一次微幅位姿+透明度变化，避免被 OLED 圆角裁切或同帧双向翻转抵消
        proMotionPulseLayer.frame = CGRect(x: 64, y: 12, width: 2, height: 2)
        proMotionPulseLayer.backgroundColor = UIColor.white.cgColor
        proMotionPulseLayer.opacity = 0
        proMotionPulseLayer.zPosition = 10
        layer.addSublayer(proMotionPulseLayer)

        layoutDisplayLayer()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window?.windowScene != nil {
            updateProMotionLink(isActive: desiredProMotionActive, range: desiredProMotionRange)
        } else {
            updateLink?.isEnabled = false
            updateLink = nil
        }
        onProMotionLinkStateChanged?()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        layoutDisplayLayer()
    }

    @MainActor
    private func handleUpdateLinkTick() {
        onProMotionTick?()
    }

    @MainActor
    func updateProMotionLink(isActive: Bool, range: CAFrameRateRange) {
        desiredProMotionActive = isActive
        desiredProMotionRange = range
        if !isActive {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            proMotionPulseLayer.opacity = 0
            CATransaction.commit()
        }
        guard window?.windowScene != nil else {
            updateLink?.isEnabled = false
            return
        }
        if updateLink == nil {
            guard isActive else { return }
            let link = UIUpdateLink(view: self)
            link.addAction { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.handleUpdateLinkTick()
                }
            }
            link.wantsImmediatePresentation = true
            link.requiresContinuousUpdates = true
            self.updateLink = link
        }
        let wasEnabled = updateLink?.isEnabled == true
        updateLink?.preferredFrameRateRange = range
        updateLink?.isEnabled = isActive
        if isActive && !wasEnabled {
            pulseProMotionCommit()
        }
    }

    @MainActor
    func pulseProMotionCommit() {
        proMotionToggle.toggle()
        let safeX = max(64.0, bounds.midX)
        let safeY = max(12.0, safeAreaInsets.top + 4.0)
        let jitterX = proMotionToggle ? 0.5 : 0.0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        proMotionPulseLayer.frame = CGRect(x: safeX + jitterX, y: safeY, width: 2, height: 2)
        proMotionPulseLayer.opacity = proMotionToggle ? 0.012 : 0.005
        CATransaction.commit()
    }

    @MainActor
    func setAspectFill(_ aspectFill: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.videoGravity = aspectFill ? .resizeAspectFill : .resizeAspect
        CATransaction.commit()
    }

    @MainActor
    func setEDREnabled(_ enabled: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.preferredDynamicRange = enabled ? .high : .standard
        CATransaction.commit()
    }

    /// 突破系统 currentEDRHeadroom=1.20x 按需死锁：在安全 headroom 下优先向系统申请高达 4.0x EDR 峰值窗口
    nonisolated static func resolveTargetEDRHeadroom(
        current: CGFloat,
        potential: CGFloat,
        isHDRContent: Bool,
        isEDREnabled: Bool
    ) -> Float {
        guard isHDRContent, isEDREnabled, potential > 1.05 else {
            return 1.0
        }
        let target = max(current, min(potential, 4.0))
        return Float(max(1.0, min(8.0, target)))
    }

    @MainActor
    @discardableResult
    func configureMetalEDR(
        isHDRContent: Bool,
        isEDREnabled: Bool,
        transferMode: UInt32 = 1,
        masteringDisplayColorVolume: Data? = nil,
        contentLightLevelInfo: Data? = nil,
        overrideHeadroom: Float? = nil
    ) -> Float {
        let potential = overrideHeadroom.map(CGFloat.init) ?? (window?.windowScene?.screen.potentialEDRHeadroom ?? 1.0)
        let current = overrideHeadroom.map(CGFloat.init) ?? (window?.windowScene?.screen.currentEDRHeadroom ?? 1.0)
        let shouldEnableEDR = isHDRContent && isEDREnabled && potential > 1.05
        let resolvedTransferMode: UInt32 = shouldEnableEDR ? transferMode : 0
        let needsMetadataUpdate = shouldEnableEDR != isMetalEDRActive
            || resolvedTransferMode != edrTransferMode
            || masteringDisplayColorVolume != edrMDCV
            || contentLightLevelInfo != edrCLLI
        if needsMetadataUpdate {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if shouldEnableEDR {
                if !isMetalEDRActive {
                    metalLayer.pixelFormat = .rgba16Float
                    metalLayer.wantsExtendedDynamicRangeContent = true
                    metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearITUR_2020)
                        ?? CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
                }
                if resolvedTransferMode == 1 {
                    if masteringDisplayColorVolume != nil || contentLightLevelInfo != nil {
                        metalLayer.edrMetadata = CAEDRMetadata.hdr10(
                            displayInfo: masteringDisplayColorVolume,
                            contentInfo: contentLightLevelInfo,
                            opticalOutputScale: 100.0
                        )
                    } else {
                        metalLayer.edrMetadata = CAEDRMetadata.hdr10(
                            minLuminance: 0.0001,
                            maxLuminance: 1000.0,
                            opticalOutputScale: 100.0
                        )
                    }
                    hasSystemEDRMetadata = true
                } else if resolvedTransferMode == 2 {
                    metalLayer.edrMetadata = CAEDRMetadata.hlg
                    hasSystemEDRMetadata = true
                } else {
                    metalLayer.edrMetadata = nil
                    hasSystemEDRMetadata = false
                }
            } else {
                metalLayer.edrMetadata = nil
                metalLayer.pixelFormat = .bgra8Unorm
                metalLayer.wantsExtendedDynamicRangeContent = false
                metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
                hasSystemEDRMetadata = false
            }
            CATransaction.commit()
            isMetalEDRActive = shouldEnableEDR
            edrTransferMode = resolvedTransferMode
            edrMDCV = masteringDisplayColorVolume
            edrCLLI = contentLightLevelInfo
        }
        if overrideHeadroom != nil {
            return shouldEnableEDR ? Float(max(1.0, min(potential, 8.0))) : 1.0
        }
        return Self.resolveTargetEDRHeadroom(
            current: current,
            potential: potential,
            isHDRContent: isHDRContent,
            isEDREnabled: isEDREnabled
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    nonisolated static func isQuarterTurnTransform(_ transform: CGAffineTransform) -> Bool {
        abs(transform.b) > abs(transform.a)
    }

    nonisolated static func normalizedRotationTransform(from transform: CGAffineTransform) -> CGAffineTransform {
        let isDegenerate = abs(transform.a) < 1e-6
            && abs(transform.b) < 1e-6
            && abs(transform.c) < 1e-6
            && abs(transform.d) < 1e-6
        if isDegenerate {
            return .identity
        }
        return CGAffineTransform(
            a: transform.a,
            b: transform.b,
            c: transform.c,
            d: transform.d,
            tx: 0,
            ty: 0
        )
    }

    nonisolated static func recommendedMetalMaxLongSide(
        outputFPS: Double,
        allowSpatialUpscale: Bool,
        isLargeTabletScreen: Bool = false,
        nativeScreenLongSide: CGFloat = 0
    ) -> CGFloat {
        if allowSpatialUpscale {
            if isLargeTabletScreen, outputFPS > 65.0 {
                return max(2560.0, min(3840.0, nativeScreenLongSide))
            }
            return outputFPS > 65.0 ? 2560.0 : 3840.0
        }
        if isLargeTabletScreen {
            let nativeCap = max(2420.0, min(2880.0, nativeScreenLongSide > 0 ? nativeScreenLongSide : 2560.0))
            return outputFPS > 65.0 ? nativeCap : max(2560.0, nativeCap)
        }
        return outputFPS > 65.0 ? 1920.0 : 2560.0
    }

    /// 原画 GPU 光流变形绘制分辨率封顶：1440×810 等非 4K 转码流在不开启超分时按原分辨（至少 1280px）绘制，避免膨胀为 2560×1440 三重缓冲占用显存
    nonisolated static func recommendedFlowWarpMetalMaxLongSide(
        sourceWidth: Int,
        sourceHeight: Int,
        outputFPS: Double,
        hasQualityEnhancement: Bool
    ) -> CGFloat {
        _ = outputFPS
        if hasQualityEnhancement {
            return 2560.0
        }
        let longSide = max(sourceWidth, sourceHeight)
        guard longSide > 0 else {
            return 1920.0
        }
        if longSide >= 2560 {
            return 2560.0
        }
        return CGFloat(max(1280, min(longSide, 2560)))
    }

    func applyVideoTransform(_ transform: CGAffineTransform) {
        guard videoTransform != transform else { return }
        videoTransform = transform
        layoutDisplayLayer()
    }

    @MainActor
    func updateMetalMaxLongSide(_ maxLongSide: CGFloat) {
        let clamped = max(640.0, maxLongSide)
        guard abs(metalMaxLongSide - clamped) > 0.5 else { return }
        metalMaxLongSide = clamped
        layoutDisplayLayer()
    }

    @MainActor
    func setMetalOverlayActive(_ active: Bool) {
        guard isMetalOverlayActive != active else { return }
        isMetalOverlayActive = active
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.isHidden = !active
        displayLayer.isHidden = false
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutDisplayLayer()
    }

    private func layoutDisplayLayer() {
        let rawScale = max(1.0, traitCollection.displayScale)
        if hasPerformedLayoutOnce
            && bounds == lastLayoutBounds
            && videoTransform == lastLayoutTransform
            && abs(rawScale - lastLayoutScale) < 0.01
            && abs(metalMaxLongSide - lastLayoutMetalCap) < 0.5 {
            return
        }
        let previousBoundsSize = lastLayoutBounds.size
        let didBoundsSizeChange = hasPerformedLayoutOnce && bounds.size != previousBoundsSize && previousBoundsSize != .zero
        hasPerformedLayoutOnce = true
        lastLayoutBounds = bounds
        lastLayoutTransform = videoTransform
        lastLayoutScale = rawScale
        lastLayoutMetalCap = metalMaxLongSide

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let isQuarterTurn = Self.isQuarterTurnTransform(videoTransform)
        let layerSize = isQuarterTurn
            ? CGSize(width: bounds.height, height: bounds.width)
            : bounds.size
        let normTransform = Self.normalizedRotationTransform(from: videoTransform)

        displayLayer.setAffineTransform(.identity)
        displayLayer.bounds = CGRect(origin: .zero, size: layerSize)
        displayLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        displayLayer.setAffineTransform(normTransform)

        metalLayer.setAffineTransform(.identity)
        metalLayer.bounds = CGRect(origin: .zero, size: layerSize)
        metalLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        metalLayer.setAffineTransform(normTransform)
        let longPt = max(layerSize.width, layerSize.height)
        let capPx = metalMaxLongSide
        let effectiveScale = (longPt * rawScale > capPx && longPt > 0) ? (capPx / longPt) : rawScale
        metalLayer.contentsScale = max(1.0, effectiveScale)
        metalLayer.drawableSize = CGSize(
            width: max(2.0, (layerSize.width * metalLayer.contentsScale).rounded()),
            height: max(2.0, (layerSize.height * metalLayer.contentsScale).rounded())
        )

        let safeX = max(64.0, bounds.midX)
        let safeY = max(12.0, safeAreaInsets.top + 4.0)
        let jitterX = proMotionToggle ? 0.5 : 0.0
        proMotionPulseLayer.frame = CGRect(x: safeX + jitterX, y: safeY, width: 2, height: 2)
        proMotionPulseLayer.zPosition = 10
        if didBoundsSizeChange {
            onLayoutBoundsChanged?()
        }
    }
}

/// Apple Silicon 光流渲染图层桥接视图
struct OpticalFlowVideoSurface: UIViewRepresentable {
    let controller: OpticalFlowPlayerController

    func makeUIView(context: Context) -> SampleBufferDisplayContainerView {
        let view = SampleBufferDisplayContainerView(frame: .zero)
        controller.attach(to: view)
        return view
    }

    func updateUIView(_ uiView: SampleBufferDisplayContainerView, context: Context) {
        uiView.applyVideoTransform(controller.videoTransform)
    }
}
