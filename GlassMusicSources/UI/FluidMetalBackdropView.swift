import CoreImage
import MetalKit
import QuartzCore
import SwiftUI
import UIKit

// MARK: - 120Hz-Friendly Off-Main-Thread Fluid Metal Backdrop
//
// Keeps the main thread and GPU budget completely clear for ProMotion 120Hz
// gestures, zoom transitions, and scrolling:
// 1. Pre-softens artwork once off-main-thread into a 320px RGBA16Float texture
//    (eliminating 8-bit gradient banding and per-frame Gaussian blur).
// 2. Renders on a dedicated serial queue so `CAMetalLayer.nextDrawable()` never
//    stalls the main thread during presentation/dismissal transitions.
// 3. Caps surface resolution at 960px (640px in Low Power Mode) and throttles
//    display link cadence to 30fps, saving >75% GPU bandwidth for 120Hz UI.

private final class FluidBackdropPipeline: @unchecked Sendable {
    private static let sharedTask = Task.detached(priority: .userInitiated) { FluidBackdropPipeline() }
    static func ready() async -> FluidBackdropPipeline { await sharedTask.value }

    struct Uniforms {
        var viewport: SIMD2<Float>
        var time: Float
        var blend: Float
        var dimFactor: Float
        var padding: Float = 0
    }

    let device: MTLDevice?
    let commandQueue: MTLCommandQueue?
    private let renderPipeline: MTLRenderPipelineState?
    private let inFlightSlots = DispatchSemaphore(value: 3)

    private init() {
        let device = MTLCreateSystemDefaultDevice()
        self.device = device
        self.commandQueue = device?.makeCommandQueue()
        do {
            let library = try device?.makeLibrary(source: Self.mslSource, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library?.makeFunction(name: "fluidBackdropVertex")
            desc.fragmentFunction = library?.makeFunction(name: "fluidBackdropFragment")
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            self.renderPipeline = try device?.makeRenderPipelineState(descriptor: desc)
        } catch {
            self.renderPipeline = nil
        }
    }

    var isReady: Bool { renderPipeline != nil && commandQueue != nil && device != nil }

    func encodeAndPresent(
        drawable: CAMetalDrawable,
        current: MTLTexture,
        previous: MTLTexture?,
        uniforms: Uniforms
    ) {
        guard let pipeline = renderPipeline,
              let queue = commandQueue,
              inFlightSlots.wait(timeout: .now()) == .success else { return }
        guard let cmd = queue.makeCommandBuffer() else {
            inFlightSlots.signal()
            return
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else {
            inFlightSlots.signal()
            return
        }
        var u = uniforms
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.setFragmentTexture(current, index: 0)
        enc.setFragmentTexture(previous ?? current, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        cmd.present(drawable)
        let slots = inFlightSlots
        cmd.addCompletedHandler { _ in slots.signal() }
        cmd.commit()
    }

    private static let mslSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    struct Uniforms {
        float2 viewport;
        float time;
        float blend;
        float dimFactor;
        float padding;
    };

    vertex VertexOut fluidBackdropVertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        return { float4(p * 2.0 - 1.0, 0.0, 1.0), float2(p.x, 1.0 - p.y) };
    }

    float2 rot2d(float2 p, float a) {
        float s = sin(a), c = cos(a);
        return float2(c * p.x - s * p.y, s * p.x + c * p.y);
    }

    float3 sampleSwirl(texture2d<float> tex, float2 uv, constant Uniforms &u) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 aspect = float2(u.viewport.x / max(u.viewport.y, 1.0), 1.0);
        float2 centered = (uv - 0.5) * aspect;
        float t = u.time;

        // Primary diagonal-safe slow rotation layer
        float2 uv0 = rot2d(centered, t * 0.085) * 0.62 + 0.5;
        float3 col = tex.sample(s, uv0).rgb;

        // Secondary counter-drifting harmonic lobes for organic Apple Music flow
        float2 drift1 = float2(sin(t * 0.13) * 0.16, cos(t * 0.11) * 0.14);
        float2 uv1 = rot2d(centered + drift1, -t * 0.065 + 1.4) * 0.58 + 0.5;
        float3 c1 = tex.sample(s, uv1).rgb;

        float2 drift2 = float2(cos(t * 0.09 + 2.1) * 0.18, sin(t * 0.14 + 0.7) * 0.16);
        float2 uv2 = rot2d(centered + drift2, t * 0.05 + 3.1) * 0.52 + 0.5;
        float3 c2 = tex.sample(s, uv2).rgb;

        float w1 = 0.36 + 0.12 * sin(uv.x * 3.14159 + t * 0.21);
        float w2 = 0.28 + 0.10 * cos(uv.y * 3.14159 - t * 0.17);
        col = mix(col, c1, w1);
        col = mix(col, c2, w2);

        // Subtle saturation lift + vertical vignette for legibility
        float luma = dot(col, float3(0.2126, 0.7152, 0.0722));
        col = mix(float3(luma), col, 1.28);
        float vignette = mix(0.84, 0.44, smoothstep(0.0, 1.0, uv.y));
        return clamp(col * vignette * u.dimFactor, 0.0, 1.0);
    }

    fragment float4 fluidBackdropFragment(
        VertexOut in [[stage_in]],
        constant Uniforms &u [[buffer(0)]],
        texture2d<float> curTex [[texture(0)]],
        texture2d<float> prevTex [[texture(1)]]
    ) {
        float3 cur = sampleSwirl(curTex, in.uv, u);
        if (u.blend < 0.999) {
            float3 prev = sampleSwirl(prevTex, in.uv, u);
            cur = mix(prev, cur, u.blend);
        }
        return float4(cur, 1.0);
    }
    """
}

private enum FluidTextureBuilder {
    private static let ciContext = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB) as Any,
        .useSoftwareRenderer: false
    ])

    static func buildHalfFloatTexture(from uiImage: UIImage, device: MTLDevice) -> MTLTexture? {
        guard let cg = uiImage.cgImage else { return nil }
        let maxSide: CGFloat = 320
        let scale = min(1, maxSide / CGFloat(max(cg.width, cg.height)))
        let width = max(1, Int((CGFloat(cg.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(cg.height) * scale).rounded()))

        let input = CIImage(cgImage: cg)
            .transformed(by: CGAffineTransform(
                scaleX: CGFloat(width) / CGFloat(cg.width),
                y: CGFloat(height) / CGFloat(cg.height)
            ))
        let boosted = input.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 1.45,
            kCIInputBrightnessKey: -0.02,
            kCIInputContrastKey: 1.06
        ])
        let blurred = boosted
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 16.0])
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }

        let rowBytes = width * 8
        var buffer = [UInt16](repeating: 0, count: width * height * 4)
        buffer.withUnsafeMutableBytes { raw in
            guard let ptr = raw.baseAddress else { return }
            ciContext.render(
                blurred,
                toBitmap: ptr,
                rowBytes: rowBytes,
                bounds: CGRect(x: 0, y: 0, width: width, height: height),
                format: .RGBAh,
                colorSpace: CGColorSpace(name: CGColorSpace.sRGB)
            )
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: ptr,
                bytesPerRow: rowBytes
            )
        }
        return texture
    }
}

private struct SendableTextureBox: @unchecked Sendable {
    let texture: MTLTexture
}

private struct SendableDeviceBox: @unchecked Sendable {
    let device: MTLDevice
}

private actor FluidTextureLRU {
    static let shared = FluidTextureLRU()
    private var cache: [URL: SendableTextureBox] = [:]
    private var order: [URL] = []

    func texture(for url: URL) -> SendableTextureBox? { cache[url] }

    func store(_ box: SendableTextureBox, for url: URL) {
        if cache[url] == nil {
            order.append(url)
            while order.count > 6 {
                let evicted = order.removeFirst()
                cache.removeValue(forKey: evicted)
            }
        }
        cache[url] = box
    }
}

private struct FluidFramePayload: @unchecked Sendable {
    let layer: CAMetalLayer
    let pipeline: FluidBackdropPipeline
    let current: MTLTexture
    let previous: MTLTexture?
    let uniforms: FluidBackdropPipeline.Uniforms

    func draw() {
        guard let drawable = layer.nextDrawable() else { return }
        pipeline.encodeAndPresent(
            drawable: drawable,
            current: current,
            previous: previous,
            uniforms: uniforms
        )
    }
}

private final class FluidBackdropFrameWorker: @unchecked Sendable {
    private let queue = DispatchQueue(
        label: "com.glassmusic.fluid-backdrop",
        qos: .userInitiated,
        autoreleaseFrequency: .workItem
    )
    private let gate = DispatchSemaphore(value: 1)

    @discardableResult
    func enqueue(_ work: @escaping @Sendable () -> Void) -> Bool {
        guard gate.wait(timeout: .now()) == .success else { return false }
        queue.async { [self] in
            defer { gate.signal() }
            work()
        }
        return true
    }
}

@MainActor
private final class FluidDisplayLinkProxy: NSObject {
    weak var owner: FluidBackdropUIView?
    @objc func tick(_ link: CADisplayLink) { owner?.tick(link) }
}

@MainActor
private final class FluidBackdropUIView: UIView {
    private var pipeline: FluidBackdropPipeline?
    private var metalLayer: CAMetalLayer?
    private let fallbackGradient = CAGradientLayer()
    private let worker = FluidBackdropFrameWorker()
    private let proxy = FluidDisplayLinkProxy()

    private nonisolated(unsafe) var displayLink: CADisplayLink?
    private nonisolated(unsafe) var initTask: Task<Void, Never>?
    private nonisolated(unsafe) var textureTask: Task<Void, Never>?

    private var currentURL: URL?
    private var currentTexture: MTLTexture?
    private var previousTexture: MTLTexture?
    private var transitionStart: CFTimeInterval?

    private var isPlaying = false
    private var isPausedForGesture = false
    private var flowTime: Double = 0
    private var lastTickTime: CFTimeInterval?
    private var needsRetryFrame = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.05, green: 0.04, blue: 0.08, alpha: 1)
        isUserInteractionEnabled = false

        fallbackGradient.colors = [
            UIColor(red: 0.14, green: 0.10, blue: 0.22, alpha: 1).cgColor,
            UIColor(red: 0.04, green: 0.04, blue: 0.07, alpha: 1).cgColor
        ]
        fallbackGradient.startPoint = CGPoint(x: 0, y: 0)
        fallbackGradient.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(fallbackGradient)

        proxy.owner = self
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )

        initTask = Task { [weak self] in
            let ready = await FluidBackdropPipeline.ready()
            guard !Task.isCancelled, let self, ready.isReady else { return }
            self.pipeline = ready
            let ml = CAMetalLayer()
            ml.device = ready.device
            ml.pixelFormat = .bgra8Unorm
            ml.framebufferOnly = true
            ml.isOpaque = true
            ml.presentsWithTransaction = false
            ml.isHidden = true
            self.layer.addSublayer(ml)
            self.metalLayer = ml
            self.updateLayerGeometry()
            if let url = self.currentURL {
                self.loadTexture(for: url)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
        displayLink?.invalidate()
        initTask?.cancel()
        textureTask?.cancel()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateLayerGeometry()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateDisplayLinkState()
        if window != nil { renderOnce() }
    }

    func update(url: URL?, isPlaying: Bool, isPausedForGesture: Bool) {
        let stateChanged = self.isPlaying != isPlaying || self.isPausedForGesture != isPausedForGesture
        self.isPlaying = isPlaying
        self.isPausedForGesture = isPausedForGesture

        if url != currentURL {
            currentURL = url
            if let url {
                loadTexture(for: url)
            } else {
                textureTask?.cancel()
                previousTexture = nil
                currentTexture = nil
                metalLayer?.isHidden = true
            }
        }
        updateDisplayLinkState()
        if stateChanged { renderOnce() }
    }

    private func loadTexture(for url: URL) {
        textureTask?.cancel()
        guard let device = pipeline?.device else { return }
        let deviceBox = SendableDeviceBox(device: device)
        textureTask = Task { [weak self] in
            if let cached = await FluidTextureLRU.shared.texture(for: url) {
                guard !Task.isCancelled, let self, self.currentURL == url else { return }
                self.applyTexture(cached.texture)
                return
            }
            guard let img = await ArtworkImageCache.shared.image(for: url), !Task.isCancelled else { return }
            let built: SendableTextureBox? = await Task.detached(priority: .userInitiated) {
                guard let tex = FluidTextureBuilder.buildHalfFloatTexture(from: img, device: deviceBox.device) else {
                    return nil
                }
                return SendableTextureBox(texture: tex)
            }.value
            guard !Task.isCancelled, let self, self.currentURL == url, let built else { return }
            await FluidTextureLRU.shared.store(built, for: url)
            self.applyTexture(built.texture)
        }
    }

    private func applyTexture(_ texture: MTLTexture) {
        previousTexture = currentTexture
        currentTexture = texture
        transitionStart = previousTexture == nil ? nil : CACurrentMediaTime()
        updateDisplayLinkState()
        renderOnce()
    }

    private func updateLayerGeometry() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if fallbackGradient.frame != bounds { fallbackGradient.frame = bounds }
        if metalLayer?.frame != bounds { metalLayer?.frame = bounds }
        CATransaction.commit()

        guard let ml = metalLayer, bounds.width > 0, bounds.height > 0 else { return }
        let cap: CGFloat = ProcessInfo.processInfo.isLowPowerModeEnabled ? 640 : 960
        let fit = min(1, cap / max(bounds.width, bounds.height))
        let targetSize = CGSize(
            width: max(1, (bounds.width * fit).rounded()),
            height: max(1, (bounds.height * fit).rounded())
        )
        guard ml.drawableSize != targetSize else { return }
        ml.drawableSize = targetSize
        renderOnce()
    }

    private var shouldRunLink: Bool {
        guard window != nil,
              metalLayer != nil,
              currentTexture != nil,
              UIApplication.shared.applicationState != .background else { return false }
        if needsRetryFrame || previousTexture != nil { return true }
        return isPlaying && !isPausedForGesture && !UIAccessibility.isReduceMotionEnabled
    }

    private func updateDisplayLinkState() {
        if shouldRunLink {
            guard displayLink == nil else { return }
            let link = CADisplayLink(target: proxy, selector: #selector(FluidDisplayLinkProxy.tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else {
            displayLink?.invalidate()
            displayLink = nil
            lastTickTime = nil
        }
    }

    @objc private func handleDidEnterBackground() {
        displayLink?.invalidate()
        displayLink = nil
        lastTickTime = nil
    }

    @objc private func handleDidBecomeActive() {
        lastTickTime = nil
        updateDisplayLinkState()
        renderOnce()
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        if let last = lastTickTime {
            let dt = min(max(now - last, 0), 0.1)
            if isPlaying && !isPausedForGesture && !UIAccessibility.isReduceMotionEnabled {
                flowTime += dt * 1.15
            }
        }
        lastTickTime = now
        renderOnce()
        updateDisplayLinkState()
    }

    private func renderOnce() {
        guard UIApplication.shared.applicationState != .background,
              window != nil,
              let pipeline,
              let ml = metalLayer,
              let cur = currentTexture,
              bounds.width > 0, bounds.height > 0 else { return }

        if ml.isHidden {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ml.isHidden = false
            CATransaction.commit()
        }

        let rawBlend = transitionStart.map { min(1.0, max(0.0, (CACurrentMediaTime() - $0) / 0.55)) } ?? 1.0
        let smoothBlend = rawBlend * rawBlend * (3.0 - 2.0 * rawBlend)
        let prev = previousTexture
        let uniforms = FluidBackdropPipeline.Uniforms(
            viewport: SIMD2(Float(bounds.width), Float(bounds.height)),
            time: Float(flowTime),
            blend: Float(smoothBlend),
            dimFactor: 0.92
        )

        let payload = FluidFramePayload(
            layer: ml,
            pipeline: pipeline,
            current: cur,
            previous: prev,
            uniforms: uniforms
        )
        let submitted = worker.enqueue {
            payload.draw()
        }
        needsRetryFrame = !submitted
        if rawBlend >= 1.0 {
            previousTexture = nil
            transitionStart = nil
        }
    }
}

struct FluidMetalBackdropView: UIViewRepresentable {
    let url: URL?
    let isPlaying: Bool
    var isPausedForGesture: Bool = false

    func makeUIView(context: Context) -> UIView {
        let view = FluidBackdropUIView(frame: .zero)
        view.update(url: url, isPlaying: isPlaying, isPausedForGesture: isPausedForGesture)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        guard let view = uiView as? FluidBackdropUIView else { return }
        view.update(url: url, isPlaying: isPlaying, isPausedForGesture: isPausedForGesture)
    }
}
