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

enum FluidBackdropShader {
    /// Compiled at runtime by `MTLDevice.makeLibrary(source:options:)`.
    /// NOTE: All `constant` address-space lookup tables MUST remain at program scope —
    /// declaring non-static `constant` local arrays inside an MSL function causes a hard
    /// Metal compile error (`automatic variable qualified with an address space`).
    static let mslSource = """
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
        float4 bandsLow;
        float2 bandsHigh;
        float energy;
        float pulse;
        float melody;
        float melodyPulse;
        float dimFactor;
        float padding;
    };

    constant float2 kLensAnchors[6] = {
        float2(0.24, 0.80), float2(0.76, 0.74), float2(0.30, 0.48),
        float2(0.72, 0.42), float2(0.45, 0.22), float2(0.80, 0.16)
    };
    constant float kLensRadii[6] = { 0.58, 0.52, 0.45, 0.41, 0.36, 0.31 };
    constant float kLensStrength[6] = { 0.38, 0.36, 0.31, 0.30, 0.28, 0.28 };
    constant float kLensTwistAngles[6] = { 0.32, -0.29, 0.27, -0.27, 0.29, -0.31 };

    vertex VertexOut fluidBackdropVertex(uint vid [[vertex_id]]) {
        float2 p = float2(float((vid << 1) & 2), float(vid & 2));
        VertexOut out;
        out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        out.uv = float2(p.x, 1.0 - p.y);
        return out;
    }

    float2 rot2d(float2 p, float a) {
        float s = sin(a), c = cos(a);
        return float2(c * p.x - s * p.y, s * p.x + c * p.y);
    }

    // 6-band acoustic lens field: low bands anchor broad bottom swells, high bands drive crisp upper eddies.
    // Combined pull is capped at 0.44 so overlapping peaks magnify cleanly without ever folding the image.
    float2 acousticLensWarp(float2 uv, constant Uniforms &u) {
        float minSide = max(min(u.viewport.x, u.viewport.y), 1.0);
        float2 aspect = u.viewport / minSide;
        float2 totalShift = float2(0.0);
        float totalPull = 0.0;

        for (uint i = 0; i < 6; ++i) {
            float lvl = (i < 4) ? u.bandsLow[i] : u.bandsHigh[i - 4];
            if (lvl < 0.002) continue;
            float phase = float(i) * 1.65;
            float2 outward = normalize(kLensAnchors[i] - 0.5);
            float2 center = kLensAnchors[i]
                + float2(sin(u.time * 0.075 + phase), cos(u.time * 0.062 + phase * 1.25)) * 0.065
                + outward * lvl * 0.11;
            float2 delta = (uv - center) * aspect;
            float2 local = rot2d(delta, u.time * 0.055 + float(i) * 1.05);
            local *= float2(1.0 / (1.0 + lvl * 0.55), 1.0 + lvl * 0.18);
            float r = kLensRadii[i] * (0.90 + lvl * 0.14);
            float falloff = exp(-dot(local, local) / (r * r)) * lvl;
            float2 twisted = rot2d(delta, kLensTwistAngles[i] * falloff);
            float weight = falloff * kLensStrength[i];
            totalShift += (twisted * (1.0 - weight) - delta) / aspect;
            totalPull += weight;
        }
        return uv + totalShift * min(1.0, 0.44 / max(totalPull, 0.001));
    }

    float3 sampleSwirl(texture2d<float> tex, float2 rawUV, constant Uniforms &u) {
        constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
        float2 uv = acousticLensWarp(rawUV, u);
        float2 point = (uv - 0.5) * u.viewport;
        float diag = max(length(u.viewport), 1.0);
        float longSide = max(max(u.viewport.x, u.viewport.y), 1.0);
        float shortSide = max(min(u.viewport.x, u.viewport.y), 1.0);
        float t = u.time;

        float lowSwell = u.bandsLow.x * 0.60 + u.bandsLow.y * 0.40;
        float zoom = 1.0 + u.energy * 0.025 + lowSwell * 0.055 + u.pulse * 0.06 + u.melodyPulse * 0.03;

        // Diagonal-sized base layer never exposes rectangular corners in portrait or landscape.
        float2 uv0 = rot2d(point, t * 0.068) / (diag * zoom) + 0.5;
        float3 col = tex.sample(s, uv0).rgb;

        // Two counter-rotating feathered harmonic cover layers.
        float2 off1 = float2(-0.34, -0.26) + float2(sin(t * 0.09 + 1.0), cos(t * 0.07 + 1.0)) * (0.11 + u.melody * 0.045);
        float2 uv1 = rot2d(point / (longSide * zoom) - off1, -t * 0.082 + 1.7) + 0.5;
        float edge1 = min(min(uv1.x, uv1.y), min(1.0 - uv1.x, 1.0 - uv1.y));
        col = mix(col, tex.sample(s, uv1).rgb, smoothstep(0.0, 0.24, edge1) * 0.72);

        float2 off2 = float2(0.30, 0.28) + float2(sin(t * 0.085 + 2.0), cos(t * 0.068 + 2.0)) * (0.11 + u.melody * 0.045);
        float2 uv2 = rot2d(point / (longSide * zoom) - off2, t * 0.056 + 3.8) + 0.5;
        float edge2 = min(min(uv2.x, uv2.y), min(1.0 - uv2.x, 1.0 - uv2.y));
        col = mix(col, tex.sample(s, uv2).rgb, smoothstep(0.0, 0.24, edge2) * 0.68);

        // Soft drifting & tilted motif overlay preserves original album composition identity.
        float2 drift = float2(sin(t * 0.25) * 0.08, sin(t * 0.19) * 0.05) * shortSide;
        float tilt = sin(t * 0.18) * 0.10;
        float breath = 1.0 + u.energy * 0.015 + lowSwell * 0.055 + u.pulse * 0.028;
        float2 motifUV = rot2d((uv - float2(0.5, 0.48)) * u.viewport - drift, tilt) / (shortSide * 1.40 * breath) + 0.5;
        float2 margin = min(motifUV, 1.0 - motifUV);
        float2 feather = smoothstep(float2(0.0), float2(0.18), margin);
        col = mix(col, tex.sample(s, motifUV).rgb, 0.48 * feather.x * feather.y);

        // Apple Music iOS 26 luminous translucent glass curve:
        // 1. Highlight-safe vibrancy preserves glowing cover hues without clipping bright pinks/whites.
        float luma = dot(col, float3(0.2126, 0.7152, 0.0722));
        float satBoost = mix(1.22, 1.05, smoothstep(0.55, 0.95, luma));
        col = mix(float3(luma), col, satBoost);

        // 2. Soft highlight shoulder keeps white lyrics & controls crisp without crushing midtones.
        float compressedLuma = luma / (1.0 + max(luma - 0.52, 0.0) * 0.72);
        col *= (luma > 0.001) ? (compressedLuma / luma) : 1.0;

        // 3. Airy upper-center glass bloom + gentle bottom readability scrim (never muddy dark).
        float2 glowPos = rawUV - float2(0.5, 0.36);
        float ambientGlow = exp(-dot(glowPos, glowPos) * 2.2) * 0.055;
        float scrim = mix(0.96, 0.68, smoothstep(0.0, 1.0, rawUV.y));
        return clamp((col + float3(ambientGlow)) * scrim * u.dimFactor, 0.0, 1.0);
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

private final class FluidBackdropPipeline: @unchecked Sendable {
    private static let sharedTask = Task.detached(priority: .userInitiated) { FluidBackdropPipeline() }
    static func ready() async -> FluidBackdropPipeline { await sharedTask.value }

    struct Uniforms {
        var viewport: SIMD2<Float>
        var time: Float
        var blend: Float
        var bandsLow: SIMD4<Float>
        var bandsHigh: SIMD2<Float>
        var energy: Float
        var pulse: Float
        var melody: Float
        var melodyPulse: Float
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
            let library = try device?.makeLibrary(source: FluidBackdropShader.mslSource, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = library?.makeFunction(name: "fluidBackdropVertex")
            desc.fragmentFunction = library?.makeFunction(name: "fluidBackdropFragment")
            desc.colorAttachments[0].pixelFormat = .bgra8Unorm
            self.renderPipeline = try device?.makeRenderPipelineState(descriptor: desc)
        } catch {
            let message = "FluidMetalBackdrop shader/pipeline compile failed: \(error.localizedDescription)"
            Task { await AppLogger.shared.log(.player, message) }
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
}

private enum FluidTextureBuilder {
    private static let ciContext = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB) as Any,
        .useSoftwareRenderer: false
    ])

    private static func buildSoftenedCIImage(from uiImage: UIImage) -> (image: CIImage, width: Int, height: Int)? {
        let maxSide: CGFloat = 256
        let scaled: CIImage
        let width: Int
        let height: Int

        if let cg = uiImage.cgImage {
            let scale = min(1, maxSide / CGFloat(max(cg.width, cg.height)))
            width = max(1, Int((CGFloat(cg.width) * scale).rounded()))
            height = max(1, Int((CGFloat(cg.height) * scale).rounded()))
            scaled = CIImage(cgImage: cg).transformed(by: CGAffineTransform(
                scaleX: CGFloat(width) / CGFloat(cg.width),
                y: CGFloat(height) / CGFloat(cg.height)
            ))
        } else if let ci = uiImage.ciImage, ci.extent.width > 0, ci.extent.height > 0 {
            let scale = min(1, maxSide / max(ci.extent.width, ci.extent.height))
            width = max(1, Int((ci.extent.width * scale).rounded()))
            height = max(1, Int((ci.extent.height * scale).rounded()))
            scaled = ci
                .transformed(by: CGAffineTransform(translationX: -ci.extent.origin.x, y: -ci.extent.origin.y))
                .transformed(by: CGAffineTransform(
                    scaleX: CGFloat(width) / ci.extent.width,
                    y: CGFloat(height) / ci.extent.height
                ))
        } else {
            return nil
        }

        let boosted = scaled.applyingFilter("CIColorControls", parameters: [
            kCIInputSaturationKey: 1.38,
            kCIInputBrightnessKey: 0.02,
            kCIInputContrastKey: 1.04
        ])
        let blurred = boosted
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 24.0])
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        return (blurred, width, height)
    }

    static func buildHalfFloatTexture(from uiImage: UIImage, device: MTLDevice) -> MTLTexture? {
        guard let softened = buildSoftenedCIImage(from: uiImage) else { return nil }
        let width = softened.width
        let height = softened.height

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
                softened.image,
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

    static func buildFallbackCGImage(from uiImage: UIImage) -> CGImage? {
        guard let softened = buildSoftenedCIImage(from: uiImage) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: softened.width, height: softened.height)
        return ciContext.createCGImage(softened.image, from: rect)
    }
}

private struct SendableTextureBox: @unchecked Sendable {
    let texture: MTLTexture
}

private struct SendableCGImageBox: @unchecked Sendable {
    let image: CGImage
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

private actor FluidFallbackImageLRU {
    static let shared = FluidFallbackImageLRU()
    private var cache: [URL: SendableCGImageBox] = [:]
    private var order: [URL] = []

    func image(for url: URL) -> SendableCGImageBox? { cache[url] }

    func store(_ box: SendableCGImageBox, for url: URL) {
        if cache[url] == nil {
            order.append(url)
            while order.count > 12 {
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
    private var pipelineResolved = false
    private var metalLayer: CAMetalLayer?
    private let fallbackGradient = CAGradientLayer()
    private let fallbackArtworkLayer = CALayer()
    private let fallbackScrimLayer = CAGradientLayer()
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
        backgroundColor = UIColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1)
        isUserInteractionEnabled = false

        // Neutral obsidian base (never hardcoded purple) while artwork loads.
        fallbackGradient.colors = [
            UIColor(red: 0.10, green: 0.10, blue: 0.12, alpha: 1).cgColor,
            UIColor(red: 0.04, green: 0.04, blue: 0.05, alpha: 1).cgColor
        ]
        fallbackGradient.startPoint = CGPoint(x: 0, y: 0)
        fallbackGradient.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(fallbackGradient)

        // CoreImage-softened artwork fallback guarantees Apple Music translucent color
        // even during cold Metal init or if GPU pipeline creation ever fails.
        fallbackArtworkLayer.contentsGravity = .resizeAspectFill
        fallbackArtworkLayer.masksToBounds = true
        fallbackArtworkLayer.opacity = 0
        layer.addSublayer(fallbackArtworkLayer)

        fallbackScrimLayer.colors = [
            UIColor(white: 0, alpha: 0.10).cgColor,
            UIColor(white: 0, alpha: 0.22).cgColor,
            UIColor(white: 0, alpha: 0.40).cgColor
        ]
        fallbackScrimLayer.startPoint = CGPoint(x: 0.5, y: 0)
        fallbackScrimLayer.endPoint = CGPoint(x: 0.5, y: 1)
        layer.addSublayer(fallbackScrimLayer)

        proxy.owner = self
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleDidEnterBackground),
            name: UIApplication.willResignActiveNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )

        initTask = Task { [weak self] in
            let ready = await FluidBackdropPipeline.ready()
            guard !Task.isCancelled, let self else { return }
            self.pipelineResolved = true
            if ready.isReady {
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
            }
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
                applyFallbackArtwork(nil)
            }
        }
        updateDisplayLinkState()
        if stateChanged { renderOnce() }
    }

    private func applyFallbackArtwork(_ cgImage: CGImage?) {
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.duration = 0.35
        fallbackArtworkLayer.add(fade, forKey: "fallbackOpacity")
        fallbackArtworkLayer.contents = cgImage
        fallbackArtworkLayer.opacity = cgImage == nil ? 0 : 0.94
    }

    private func loadTexture(for url: URL) {
        textureTask?.cancel()
        if let device = pipeline?.device {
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
            return
        }

        // Metal still initializing or unavailable: load CoreImage-softened artwork fallback immediately.
        guard pipelineResolved || fallbackArtworkLayer.contents == nil else { return }
        textureTask = Task { [weak self] in
            if let cached = await FluidFallbackImageLRU.shared.image(for: url) {
                guard !Task.isCancelled, let self, self.currentURL == url else { return }
                self.applyFallbackArtwork(cached.image)
                return
            }
            guard let img = await ArtworkImageCache.shared.image(for: url), !Task.isCancelled else { return }
            let built: SendableCGImageBox? = await Task.detached(priority: .userInitiated) {
                guard let cg = FluidTextureBuilder.buildFallbackCGImage(from: img) else { return nil }
                return SendableCGImageBox(image: cg)
            }.value
            guard !Task.isCancelled, let self, self.currentURL == url, let built else { return }
            await FluidFallbackImageLRU.shared.store(built, for: url)
            self.applyFallbackArtwork(built.image)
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
        if fallbackArtworkLayer.frame != bounds { fallbackArtworkLayer.frame = bounds }
        if fallbackScrimLayer.frame != bounds { fallbackScrimLayer.frame = bounds }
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
              UIApplication.shared.applicationState == .active else { return false }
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
        let spec = AudioSpectrumEngine.shared.sample(isPlaying: isPlaying && !isPausedForGesture, time: flowTime)
        if let last = lastTickTime {
            let dt = min(max(now - last, 0), 0.1)
            if isPlaying && !isPausedForGesture && !UIAccessibility.isReduceMotionEnabled {
                let speed = 1.05 + Double(spec.energy) * 0.45 + Double(spec.pulse) * 0.55
                flowTime += dt * speed
            }
        }
        lastTickTime = now
        renderOnce(spectrum: spec)
        updateDisplayLinkState()
    }

    private func renderOnce(spectrum: AudioSpectrumSnapshot? = nil) {
        guard UIApplication.shared.applicationState == .active,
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
        let spec = spectrum ?? AudioSpectrumEngine.shared.sample(isPlaying: isPlaying && !isPausedForGesture, time: flowTime)
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let uniforms = FluidBackdropPipeline.Uniforms(
            viewport: SIMD2(Float(bounds.width), Float(bounds.height)),
            time: Float(flowTime),
            blend: Float(smoothBlend),
            bandsLow: reduceMotion ? .zero : spec.bandsLow,
            bandsHigh: reduceMotion ? .zero : spec.bandsHigh,
            energy: reduceMotion ? 0 : spec.energy,
            pulse: reduceMotion ? 0 : spec.pulse,
            melody: reduceMotion ? 0 : spec.melody,
            melodyPulse: reduceMotion ? 0 : spec.melodyPulse,
            dimFactor: 0.96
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
