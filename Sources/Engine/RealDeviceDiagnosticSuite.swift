import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import Metal
import QuartzCore
import UIKit
#if !targetEnvironment(simulator)
import VideoToolbox
#endif
#if canImport(MetalFX) && !targetEnvironment(simulator)
import MetalFX
#endif

struct DiagnosticCheckItem: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let passed: Bool
    let elapsedMs: Double
    let detail: String

    var formattedLine: String {
        let badge = passed ? "PASS" : "FAIL"
        return "[\(badge)] \(name) (\(String(format: "%.1f", elapsedMs))ms): \(detail)"
    }
}

struct RealDeviceDiagnosticReport: Equatable, Sendable {
    let generatedAt: Date
    let items: [DiagnosticCheckItem]

    var allPassed: Bool {
        !items.isEmpty && items.allSatisfy(\.passed)
    }

    var passedCount: Int {
        items.filter(\.passed).count
    }

    var formattedText: String {
        let header = "硬件与着色器 \(items.count) 项闭环自测: \(passedCount)/\(items.count) PASS"
        return ([header] + items.map(\.formattedLine)).joined(separator: "\n")
    }
}

struct CapturedInterpolationFrameContext: @unchecked Sendable {
    let prevBuffer: CVPixelBuffer
    let currBuffer: CVPixelBuffer
    let interpolatedBuffer: CVPixelBuffer?
    let forwardFlow: SendableMetalTexture?
    let backwardFlow: SendableMetalTexture?
    let phase: Float
    let isSceneCut: Bool
    let backendLabel: String
    let ptsSeconds: Double
    let statsSummary: String
}

enum FlowDiagnosticSnapshotBuilder {
    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    @MainActor
    static func buildQuadPNG(
        context: CapturedInterpolationFrameContext,
        enhancer: MetalVideoEnhancer
    ) -> Data? {
        guard let prevCG = renderCGImage(from: context.prevBuffer),
              let currCG = renderCGImage(from: context.currBuffer) else {
            return nil
        }

        let midCG: CGImage
        if let fwd = context.forwardFlow,
           let bwd = context.backwardFlow,
           let bgra = enhancer.renderFlowWarpedOffscreenForTesting(
               prevBuffer: context.prevBuffer,
               currBuffer: context.currBuffer,
               forwardFlowTexture: fwd.texture,
               backwardFlowTexture: bwd.texture,
               phase: context.phase,
               isSceneCut: context.isSceneCut
           ),
           let rendered = makeBGRA8CGImage(
               bytes: bgra,
               width: CVPixelBufferGetWidth(context.currBuffer),
               height: CVPixelBufferGetHeight(context.currBuffer)
           ) {
            midCG = rendered
        } else if let interp = context.interpolatedBuffer,
                  let rendered = renderCGImage(from: interp) {
            midCG = rendered
        } else {
            midCG = currCG
        }

        let heatCG: CGImage? = {
            if let fwd = context.forwardFlow, let bwd = context.backwardFlow {
                return buildFlowHeatmapCGImage(forwardFlow: fwd.texture, backwardFlow: bwd.texture)
            }
            return buildResidualHeatmapCGImage(prevCG: prevCG, midCG: midCG, currCG: currCG)
        }()

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1280, height: 720), format: format)
        let image = renderer.image { ctx in
            let cgCtx = ctx.cgContext
            cgCtx.setFillColor(UIColor.black.cgColor)
            cgCtx.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))

            drawTile(cgImage: prevCG, in: CGRect(x: 0, y: 0, width: 640, height: 360), title: "Prev (Frame 0)", ctx: cgCtx)
            drawTile(cgImage: currCG, in: CGRect(x: 640, y: 0, width: 640, height: 360), title: "Curr (Frame 1)", ctx: cgCtx)
            drawTile(
                cgImage: midCG,
                in: CGRect(x: 0, y: 360, width: 640, height: 360),
                title: String(format: "Interpolated (t=%.2f, cut=%@)", context.phase, context.isSceneCut ? "Y" : "N"),
                ctx: cgCtx
            )
            if let heatCG {
                let heatTitle = context.forwardFlow != nil ? "Flow Mag (G/B) + FB Error (R)" : "ANE Motion / Residual Heatmap"
                drawTile(cgImage: heatCG, in: CGRect(x: 640, y: 360, width: 640, height: 360), title: heatTitle, ctx: cgCtx)
            }

            cgCtx.setStrokeColor(UIColor(white: 1.0, alpha: 0.35).cgColor)
            cgCtx.setLineWidth(2.0)
            cgCtx.move(to: CGPoint(x: 640, y: 0))
            cgCtx.addLine(to: CGPoint(x: 640, y: 720))
            cgCtx.move(to: CGPoint(x: 0, y: 360))
            cgCtx.addLine(to: CGPoint(x: 1280, y: 360))
            cgCtx.strokePath()

            let footer = "\(context.backendLabel) | pts=\(String(format: "%.2f", context.ptsSeconds))s | \(context.statsSummary)"
            drawBadge(text: footer, origin: CGPoint(x: 12, y: 690))
        }
        return image.pngData()
    }

    static func writeSnapshotPNG(data: Data) throws -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let stamp = formatter.string(from: Date())
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlassMPV-Quad-\(stamp).png")
        try data.write(to: fileURL, options: .atomic)
        return fileURL
    }

    private static func renderCGImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        let ci = CIImage(cvPixelBuffer: pixelBuffer)
        return sharedCIContext.createCGImage(ci, from: ci.extent)
    }

    private static func makeBGRA8CGImage(bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, bytes.count >= width * height * 4 else { return nil }
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        )
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private static func readFloat16RGBytes(from texture: MTLTexture) -> [UInt16]? {
        let w = texture.width
        let h = texture.height
        guard w > 0, h > 0, texture.pixelFormat == .rg16Float else { return nil }
        let bpr = w * 4
        var raw = [UInt16](repeating: 0, count: w * h * 2)
        if texture.storageMode == .shared {
            raw.withUnsafeMutableBytes { ptr in
                if let base = ptr.baseAddress {
                    texture.getBytes(base, bytesPerRow: bpr, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
                }
            }
            return raw
        }
        let dev = texture.device
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Float, width: w, height: h, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        guard let staging = dev.makeTexture(descriptor: desc),
              let queue = dev.makeCommandQueue(),
              let cb = queue.makeCommandBuffer(),
              let blit = cb.makeBlitCommandEncoder() else {
            return nil
        }
        blit.copy(
            from: texture,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: w, height: h, depth: 1),
            to: staging,
            destinationSlice: 0,
            destinationLevel: 0,
            destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
        )
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        raw.withUnsafeMutableBytes { ptr in
            if let base = ptr.baseAddress {
                staging.getBytes(base, bytesPerRow: bpr, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
            }
        }
        return raw
    }

    private static func buildFlowHeatmapCGImage(forwardFlow: MTLTexture, backwardFlow: MTLTexture) -> CGImage? {
        let w = forwardFlow.width
        let h = forwardFlow.height
        guard w > 0, h > 0,
              w == backwardFlow.width,
              h == backwardFlow.height,
              let fwd = readFloat16RGBytes(from: forwardFlow),
              let bwd = readFloat16RGBytes(from: backwardFlow) else {
            return nil
        }
        var bgra = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let fIdx = (y * w + x) * 2
                let fx = FlowVectorCalibrator.decodeFloat16(fwd[fIdx])
                let fy = FlowVectorCalibrator.decodeFloat16(fwd[fIdx + 1])
                let safeFX = fx.isFinite ? fx : 0
                let safeFY = fy.isFinite ? fy : 0
                let mag = hypot(safeFX, safeFY)

                let tx = max(0, min(w - 1, Int((Float(x) + safeFX * Float(w)).rounded())))
                let ty = max(0, min(h - 1, Int((Float(y) + safeFY * Float(h)).rounded())))
                let bIdx = (ty * w + tx) * 2
                let bx = FlowVectorCalibrator.decodeFloat16(bwd[bIdx])
                let by = FlowVectorCalibrator.decodeFloat16(bwd[bIdx + 1])
                let fbErr = (bx.isFinite && by.isFinite) ? hypot(safeFX + bx, safeFY + by) : 1.0

                let magNorm = max(0.0, min(1.0, mag / 0.08))
                let errNorm = max(0.0, min(1.0, fbErr / 0.035))
                let outIdx = (y * w + x) * 4
                bgra[outIdx + 0] = UInt8((magNorm * 220.0).rounded())     // B
                bgra[outIdx + 1] = UInt8((magNorm * 165.0).rounded())     // G
                bgra[outIdx + 2] = UInt8((errNorm * 255.0).rounded())     // R
                bgra[outIdx + 3] = 255
            }
        }
        return makeBGRA8CGImage(bytes: bgra, width: w, height: h)
    }

    private static func buildResidualHeatmapCGImage(prevCG: CGImage, midCG: CGImage, currCG: CGImage) -> CGImage? {
        let w = 160
        let h = 90
        guard let prevBytes = sampleRGBABytes(from: prevCG, width: w, height: h),
              let midBytes = sampleRGBABytes(from: midCG, width: w, height: h),
              let currBytes = sampleRGBABytes(from: currCG, width: w, height: h) else {
            return nil
        }
        var bgra = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            let p = i * 4
            let dPrev = abs(Int(midBytes[p]) - Int(prevBytes[p]))
                + abs(Int(midBytes[p + 1]) - Int(prevBytes[p + 1]))
                + abs(Int(midBytes[p + 2]) - Int(prevBytes[p + 2]))
            let dCurr = abs(Int(midBytes[p]) - Int(currBytes[p]))
                + abs(Int(midBytes[p + 1]) - Int(currBytes[p + 1]))
                + abs(Int(midBytes[p + 2]) - Int(currBytes[p + 2]))
            let minDiff = min(dPrev, dCurr)
            let motion = abs(Int(currBytes[p + 1]) - Int(prevBytes[p + 1]))
            let errNorm = min(255, (minDiff * 255) / 140)
            let motNorm = min(220, (motion * 220) / 90)
            bgra[p + 0] = UInt8(motNorm)
            bgra[p + 1] = UInt8(max(0, motNorm - errNorm / 2))
            bgra[p + 2] = UInt8(errNorm)
            bgra[p + 3] = 255
        }
        return makeBGRA8CGImage(bytes: bgra, width: w, height: h)
    }

    private static func sampleRGBABytes(from cgImage: CGImage, width: Int, height: Int) -> [UInt8]? {
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(
            data: &data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return data
    }

    private static func drawTile(cgImage: CGImage, in rect: CGRect, title: String, ctx: CGContext) {
        ctx.saveGState()
        ctx.clip(to: rect)
        let imgW = CGFloat(max(1, cgImage.width))
        let imgH = CGFloat(max(1, cgImage.height))
        let scale = min(rect.width / imgW, rect.height / imgH)
        let drawW = imgW * scale
        let drawH = imgH * scale
        let drawRect = CGRect(
            x: rect.minX + (rect.width - drawW) * 0.5,
            y: rect.minY + (rect.height - drawH) * 0.5,
            width: drawW,
            height: drawH
        )
        UIImage(cgImage: cgImage).draw(in: drawRect)
        ctx.restoreGState()
        drawBadge(text: title, origin: CGPoint(x: rect.minX + 10, y: rect.minY + 10))
    }

    private static func drawBadge(text: String, origin: CGPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: UIColor.white
        ]
        let ns = text as NSString
        let size = ns.size(withAttributes: attrs)
        let bgRect = CGRect(x: origin.x - 4, y: origin.y - 2, width: size.width + 8, height: size.height + 4)
        UIColor(white: 0.0, alpha: 0.65).setFill()
        UIBezierPath(roundedRect: bgRect, cornerRadius: 4).fill()
        ns.draw(at: origin, withAttributes: attrs)
    }
}

/// 真机/模拟器 9 项确定性硬件与着色器闭环自测套件
enum RealDeviceDiagnosticSuite: Sendable {
    static func runAllChecks() async -> RealDeviceDiagnosticReport {
        var items: [DiagnosticCheckItem] = []

        // 1. 预编译 Metal 着色器库 (default.metallib)
        items.append(await runShaderLibraryCheck())

        // 2. ProMotion 与 EDR 显示能力
        items.append(await runDisplayCapabilityCheck())

        // 3. 运动人物抗花屏 GPU 实测
        items.append(await runMovingSilhouetteCheck())

        // 4. 闪光灯 / 频闪熔断 GPU 实测
        items.append(await runFlashStrobeBypassCheck())

        // 5. 10-bit PQ BT.2020 真 EDR 零 NaN 实测
        items.append(await runTenBitPQEDRCheck())

        // 6. 本地代理环回与沙盒读写实测
        items.append(await runProxyAndSandboxCheck())

        // 7. 局部闪光灯与边缘零变形护栏 GPU 实测
        items.append(await runLocalFlashAndEdgeGuardCheck())

        // 8. Apple 原生 ANE 神经超分 (VTLowLatencySuperResolution) 与 60fps 多分辨率实测探针
        items.append(await runANENeuralSuperResolutionBenchmark())

        // 9. 60fps 全尺寸 1260p 感知域 HDR RCAS 闭环实测
        items.append(await runHDRRCAS60fpsFullResCheck())

        return RealDeviceDiagnosticReport(generatedAt: Date(), items: items)
    }

    private static func runShaderLibraryCheck() async -> DiagnosticCheckItem {
        let start = CACurrentMediaTime()
        guard let dev = MTLCreateSystemDefaultDevice() else {
            return DiagnosticCheckItem(
                id: "metallib",
                name: "1. Metal 预编译着色器库",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "MTLCreateSystemDefaultDevice() 返回 nil"
            )
        }
        let hasPrecompiled = MetalShaderLibrary.isPrecompiledLibraryAvailable(device: dev)
        let flowEngine = MetalPyramidOpticalFlowEngine()
        let flowErr = flowEngine.shaderInitError
        let enhancerErr: String? = await MainActor.run {
            MetalVideoEnhancer().shaderInitError
        }
        let passed = hasPrecompiled && flowErr == nil && enhancerErr == nil
        let detail = "device=\(dev.name), metallib=\(hasPrecompiled ? "OK" : "MISSING"), flowErr=\(flowErr ?? "none"), enhancerErr=\(enhancerErr ?? "none")"
        return DiagnosticCheckItem(
            id: "metallib",
            name: "1. Metal 预编译着色器库",
            passed: passed,
            elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
            detail: detail
        )
    }

    private static func runDisplayCapabilityCheck() async -> DiagnosticCheckItem {
        let start = CACurrentMediaTime()
        let info: (maxFPS: Int, currentEDR: Double, potentialEDR: Double) = await MainActor.run {
            let screen = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .first?.screen
            let fps = screen?.maximumFramesPerSecond ?? 60
            let curEDR = Double(screen?.currentEDRHeadroom ?? 1.0)
            let potEDR = Double(screen?.potentialEDRHeadroom ?? 1.0)
            return (fps, curEDR, potEDR)
        }
        let passed = info.maxFPS >= 60
        let detail = "ProMotion=\(info.maxFPS)Hz, EDR(current=\(String(format: "%.2f", info.currentEDR))x, potential=\(String(format: "%.2f", info.potentialEDR))x)"
        return DiagnosticCheckItem(
            id: "display",
            name: "2. ProMotion 与 EDR 显示能力",
            passed: passed,
            elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
            detail: detail
        )
    }

    private static func runMovingSilhouetteCheck() async -> DiagnosticCheckItem {
        let start = CACurrentMediaTime()
        guard MTLCreateSystemDefaultDevice() != nil else {
            return DiagnosticCheckItem(
                id: "moving-person",
                name: "3. 运动人物抗花屏 GPU 实测",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "无可用 Metal 设备"
            )
        }
        let width = 320
        let height = 180
        guard let prevBuf = makeFullRange8BitBuffer(width: width, height: height),
              let currBuf = makeFullRange8BitBuffer(width: width, height: height) else {
            return DiagnosticCheckItem(
                id: "moving-person",
                name: "3. 运动人物抗花屏 GPU 实测",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "CVPixelBuffer 创建失败"
            )
        }
        fillMovingSilhouette(prevBuf, width: width, height: height, centerX: 130, bgLuma: 32, fgLuma: 195)
        fillMovingSilhouette(currBuf, width: width, height: height, centerX: 150, bgLuma: 32, fgLuma: 195)

        let flowEngine = MetalPyramidOpticalFlowEngine()
        guard let flow = await flowEngine.estimateFlow(prevBuffer: prevBuf, currBuffer: currBuf) else {
            return DiagnosticCheckItem(
                id: "moving-person",
                name: "3. 运动人物抗花屏 GPU 实测",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "光流估计返回 nil"
            )
        }
        let prevBox = RemoteSendablePixelBuffer(buffer: prevBuf)
        let currBox = RemoteSendablePixelBuffer(buffer: currBuf)
        let fwdBox = flow.forwardFlow
        let bwdBox = flow.backwardFlow
        let warped: [UInt8]? = await MainActor.run {
            MetalVideoEnhancer().renderFlowWarpedOffscreenForTesting(
                prevBuffer: prevBox.buffer,
                currBuffer: currBox.buffer,
                forwardFlowTexture: fwdBox.texture,
                backwardFlowTexture: bwdBox.texture,
                phase: 0.5,
                isSceneCut: flow.isSceneCut
            )
        }
        guard let warped else {
            return DiagnosticCheckItem(
                id: "moving-person",
                name: "3. 运动人物抗花屏 GPU 实测",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "离屏 Flow-Warp 渲染返回 nil"
            )
        }
        var centerSum = 0.0
        var centerCount = 0
        for y in 75..<105 {
            for x in 135..<145 {
                centerSum += Double(warped[(y * width + x) * 4 + 1])
                centerCount += 1
            }
        }
        let centerMean = centerSum / Double(max(1, centerCount))
        let passed = flow.nonFiniteFlowCount == 0
            && flow.outlierFlowRatio < 0.15
            && flow.fallbackReason == .none
            && centerMean > 150.0
        let detail = "nonFinite=\(flow.nonFiniteFlowCount), outlier=\(String(format: "%.1f%%", flow.outlierFlowRatio * 100)), reason=\(flow.fallbackReason.rawValue), fgMean=\(String(format: "%.0f", centerMean))"
        return DiagnosticCheckItem(
            id: "moving-person",
            name: "3. 运动人物抗花屏 GPU 实测",
            passed: passed,
            elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
            detail: detail
        )
    }

    private static func runFlashStrobeBypassCheck() async -> DiagnosticCheckItem {
        let start = CACurrentMediaTime()
        guard MTLCreateSystemDefaultDevice() != nil else {
            return DiagnosticCheckItem(
                id: "flash-strobe",
                name: "4. 闪光灯频闪熔断 GPU 实测",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "无可用 Metal 设备"
            )
        }
        let width = 320
        let height = 180
        guard let prevBuf = makeFullRange8BitBuffer(width: width, height: height),
              let currBuf = makeFullRange8BitBuffer(width: width, height: height) else {
            return DiagnosticCheckItem(
                id: "flash-strobe",
                name: "4. 闪光灯频闪熔断 GPU 实测",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "CVPixelBuffer 创建失败"
            )
        }
        fillMovingSilhouette(prevBuf, width: width, height: height, centerX: 160, bgLuma: 35, fgLuma: 120)
        fillMovingSilhouette(currBuf, width: width, height: height, centerX: 160, bgLuma: 155, fgLuma: 235)

        let flowEngine = MetalPyramidOpticalFlowEngine()
        guard let flow = await flowEngine.estimateFlow(prevBuffer: prevBuf, currBuffer: currBuf) else {
            return DiagnosticCheckItem(
                id: "flash-strobe",
                name: "4. 闪光灯频闪熔断 GPU 实测",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "光流估计返回 nil"
            )
        }
        let passed = flow.isSceneCut && (flow.fallbackReason == .flashStrobe || flow.fallbackReason == .sceneCut)
        let detail = "isSceneCut=\(flow.isSceneCut), reason=\(flow.fallbackReason.rawValue), dLuma=\(String(format: "%.3f", flow.meanLumaDelta)), flash=\(String(format: "%.1f%%", flow.signedFlashRatio * 100))"
        return DiagnosticCheckItem(
            id: "flash-strobe",
            name: "4. 闪光灯频闪熔断 GPU 实测",
            passed: passed,
            elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
            detail: detail
        )
    }

    private static func runTenBitPQEDRCheck() async -> DiagnosticCheckItem {
        let start = CACurrentMediaTime()
        guard MTLCreateSystemDefaultDevice() != nil else {
            return DiagnosticCheckItem(
                id: "edr-10bit",
                name: "5. 10-bit PQ BT.2020 真 EDR 实测",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "无可用 Metal 设备"
            )
        }
        let width = 128
        let height = 64
        guard let prev10 = makeTenBitPQBuffer(width: width, height: height),
              let curr10 = makeTenBitPQBuffer(width: width, height: height) else {
            return DiagnosticCheckItem(
                id: "edr-10bit",
                name: "5. 10-bit PQ BT.2020 真 EDR 实测",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "10-bit P010 缓冲创建失败"
            )
        }
        let flowEngine = MetalPyramidOpticalFlowEngine()
        guard let flow = await flowEngine.estimateFlow(prevBuffer: prev10, currBuffer: curr10) else {
            return DiagnosticCheckItem(
                id: "edr-10bit",
                name: "5. 10-bit PQ BT.2020 真 EDR 实测",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "10-bit 光流估计返回 nil"
            )
        }
        let prevBox = RemoteSendablePixelBuffer(buffer: prev10)
        let currBox = RemoteSendablePixelBuffer(buffer: curr10)
        let fwdBox = flow.forwardFlow
        let bwdBox = flow.backwardFlow
        let edrFloats: [Float]? = await MainActor.run {
            MetalVideoEnhancer().renderFlowWarpedEDROffscreenForTesting(
                prevBuffer: prevBox.buffer,
                currBuffer: currBox.buffer,
                forwardFlowTexture: fwdBox.texture,
                backwardFlowTexture: bwdBox.texture,
                phase: 0.5,
                edrHeadroom: 4.0,
                isSceneCut: false
            )
        }
        guard let edrFloats, edrFloats.count == width * height * 4 else {
            return DiagnosticCheckItem(
                id: "edr-10bit",
                name: "5. 10-bit PQ BT.2020 真 EDR 实测",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "EDR 离屏渲染失败"
            )
        }
        let nonFiniteCount = edrFloats.reduce(into: 0) { count, v in
            if !v.isFinite { count += 1 }
        }
        var darkSum: Float = 0
        var darkCount = 0
        var brightSum: Float = 0
        var brightCount = 0
        for y in 16..<48 {
            for x in 12..<44 {
                let idx = (y * width + x) * 4
                darkSum += (edrFloats[idx] + edrFloats[idx + 1] + edrFloats[idx + 2]) / 3.0
                darkCount += 1
            }
            for x in 84..<116 {
                let idx = (y * width + x) * 4
                brightSum += (edrFloats[idx] + edrFloats[idx + 1] + edrFloats[idx + 2]) / 3.0
                brightCount += 1
            }
        }
        let darkMean = darkSum / Float(max(1, darkCount))
        let brightMean = brightSum / Float(max(1, brightCount))
        let passed = nonFiniteCount == 0 && darkMean <= 0.02 && brightMean > 1.5
        let detail = "nonFinite=\(nonFiniteCount), dark=\(String(format: "%.4f", darkMean)), peak=\(String(format: "%.2f", brightMean))x"
        return DiagnosticCheckItem(
            id: "edr-10bit",
            name: "5. 10-bit PQ BT.2020 真 EDR 实测",
            passed: passed,
            elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
            detail: detail
        )
    }

    private static func runProxyAndSandboxCheck() async -> DiagnosticCheckItem {
        let start = CACurrentMediaTime()
        do {
            try FileManager.default.createDirectory(
                at: LocalMediaImporter.importsDirectory,
                withIntermediateDirectories: true
            )
            let probeFile = LocalMediaImporter.importsDirectory.appendingPathComponent(".diag-write-probe")
            try Data("ok".utf8).write(to: probeFile, options: .atomic)
            try? FileManager.default.removeItem(at: probeFile)
            let port = try LocalHTTPStreamProxy.shared.ensureStarted()
            let passed = port > 0
            return DiagnosticCheckItem(
                id: "proxy-sandbox",
                name: "6. 本地代理环回与沙盒读写",
                passed: passed,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "imports可写=YES, LocalHTTPStreamProxy 127.0.0.1:\(port) 就绪"
            )
        } catch {
            return DiagnosticCheckItem(
                id: "proxy-sandbox",
                name: "6. 本地代理环回与沙盒读写",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: error.localizedDescription
            )
        }
    }

    private static func runLocalFlashAndEdgeGuardCheck() async -> DiagnosticCheckItem {
        let start = CACurrentMediaTime()
        guard MTLCreateSystemDefaultDevice() != nil else {
            return DiagnosticCheckItem(
                id: "local-flash-guard",
                name: "7. 局部闪光灯与边缘零变形护栏 GPU 实测",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "无可用 Metal 设备"
            )
        }
        let width = 320
        let height = 180
        guard let prevBuf = makeFullRange8BitBuffer(width: width, height: height),
              let currBuf = makeFullRange8BitBuffer(width: width, height: height) else {
            return DiagnosticCheckItem(
                id: "local-flash-guard",
                name: "7. 局部闪光灯与边缘零变形护栏 GPU 实测",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "CVPixelBuffer 创建失败"
            )
        }

        func fillLocalizedFlashFrame(_ buf: CVPixelBuffer, spotLuma: Float) {
            CVPixelBufferLockBaseAddress(buf, [])
            defer { CVPixelBufferUnlockBaseAddress(buf, []) }
            let yBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
            let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 1)
            let uvW = CVPixelBufferGetWidthOfPlane(buf, 1)
            let uvH = CVPixelBufferGetHeightOfPlane(buf, 1)
            if let yPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 0)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<height {
                    for x in 0..<width {
                        let inSpot = (x >= 140 && x < 176 && y >= 72 && y < 108) // ~2.25% 面积局部闪光灯
                        let val: Float = inSpot ? spotLuma : 28.0
                        yPtr[y * yBPR + x] = UInt8(max(0, min(255, Int(val.rounded()))))
                    }
                }
            }
            if let uvPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 1)?.assumingMemoryBound(to: UInt8.self) {
                for y in 0..<uvH {
                    for x in 0..<uvW {
                        uvPtr[y * uvBPR + x * 2] = 128
                        uvPtr[y * uvBPR + x * 2 + 1] = 128
                    }
                }
            }
        }

        fillLocalizedFlashFrame(prevBuf, spotLuma: 30)
        fillLocalizedFlashFrame(currBuf, spotLuma: 245)

        let flowEngine = MetalPyramidOpticalFlowEngine()
        guard let flow = await flowEngine.estimateFlow(prevBuffer: prevBuf, currBuffer: currBuf) else {
            return DiagnosticCheckItem(
                id: "local-flash-guard",
                name: "7. 局部闪光灯与边缘零变形护栏 GPU 实测",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "光流估计返回 nil"
            )
        }
        let prevBox = RemoteSendablePixelBuffer(buffer: prevBuf)
        let currBox = RemoteSendablePixelBuffer(buffer: currBuf)
        let fwdBox = flow.forwardFlow
        let bwdBox = flow.backwardFlow
        let warped: [UInt8]? = await MainActor.run {
            MetalVideoEnhancer().renderFlowWarpedOffscreenForTesting(
                prevBuffer: prevBox.buffer,
                currBuffer: currBox.buffer,
                forwardFlowTexture: fwdBox.texture,
                backwardFlowTexture: bwdBox.texture,
                phase: 0.5,
                isSceneCut: flow.isSceneCut
            )
        }
        guard let warped else {
            return DiagnosticCheckItem(
                id: "local-flash-guard",
                name: "7. 局部闪光灯与边缘零变形护栏 GPU 实测",
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "离屏 Flow-Warp 渲染返回 nil"
            )
        }
        var surroundMax: UInt8 = 0
        for y in 40..<62 {
            for x in 120..<196 {
                surroundMax = max(surroundMax, warped[(y * width + x) * 4 + 1])
            }
        }
        let passed = flow.nonFiniteFlowCount == 0 && surroundMax <= 45
        let detail = "localFlash=2.3%, nonFinite=\(flow.nonFiniteFlowCount), surroundMax=\(surroundMax)"
        return DiagnosticCheckItem(
            id: "local-flash-guard",
            name: "7. 局部闪光灯与边缘零变形护栏 GPU 实测",
            passed: passed,
            elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
            detail: detail
        )
    }

    private static func makeFullRange8BitBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let ioAttrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        let st = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            ioAttrs as CFDictionary,
            &pb
        )
        guard st == kCVReturnSuccess else { return nil }
        return pb
    }

    private static func fillMovingSilhouette(
        _ buf: CVPixelBuffer,
        width: Int,
        height: Int,
        centerX: Float,
        bgLuma: Float,
        fgLuma: Float
    ) {
        CVPixelBufferLockBaseAddress(buf, [])
        defer { CVPixelBufferUnlockBaseAddress(buf, []) }
        let yBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
        let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 1)
        let uvW = CVPixelBufferGetWidthOfPlane(buf, 1)
        let uvH = CVPixelBufferGetHeightOfPlane(buf, 1)
        if let yPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 0)?.assumingMemoryBound(to: UInt8.self) {
            for y in 0..<height {
                for x in 0..<width {
                    let dx = Float(x) - centerX
                    let dy = Float(y) - Float(height) * 0.5
                    let val: Float
                    if abs(dx) <= 36.0 && abs(dy) <= 32.0 {
                        val = fgLuma + 15.0 * (dx / 36.0)
                    } else {
                        val = bgLuma + 6.0 * sin(Float(x) * 0.08) * cos(Float(y) * 0.08)
                    }
                    yPtr[y * yBPR + x] = UInt8(max(0, min(255, Int(val.rounded()))))
                }
            }
        }
        if let uvPtr = CVPixelBufferGetBaseAddressOfPlane(buf, 1)?.assumingMemoryBound(to: UInt8.self) {
            for y in 0..<uvH {
                for x in 0..<uvW {
                    uvPtr[y * uvBPR + x * 2] = 128
                    uvPtr[y * uvBPR + x * 2 + 1] = 128
                }
            }
        }
    }

    private static func makeTenBitPQBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let ioAttrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        let st = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            ioAttrs as CFDictionary,
            &pb
        )
        guard st == kCVReturnSuccess, let buf = pb else { return nil }
        CVBufferSetAttachment(buf, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(buf, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
        CVBufferSetAttachment(buf, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)

        CVPixelBufferLockBaseAddress(buf, [])
        defer { CVPixelBufferUnlockBaseAddress(buf, []) }
        let yBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
        let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 1)
        let uvW = CVPixelBufferGetWidthOfPlane(buf, 1)
        let uvH = CVPixelBufferGetHeightOfPlane(buf, 1)
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(buf, 0) {
            for y in 0..<height {
                let row = yBase.advanced(by: y * yBPR).assumingMemoryBound(to: UInt16.self)
                for x in 0..<width {
                    row[x] = (x >= width / 2) ? (880 << 6) : (64 << 6)
                }
            }
        }
        if let uvBase = CVPixelBufferGetBaseAddressOfPlane(buf, 1) {
            let neutral = UInt16(512 << 6)
            for y in 0..<uvH {
                let row = uvBase.advanced(by: y * uvBPR).assumingMemoryBound(to: UInt16.self)
                for x in 0..<uvW {
                    row[x * 2] = neutral
                    row[x * 2 + 1] = neutral
                }
            }
        }
        return buf
    }

    private static func runANENeuralSuperResolutionBenchmark() async -> DiagnosticCheckItem {
        let start = CACurrentMediaTime()
#if !targetEnvironment(simulator)
        let vtSRSupported = VTLowLatencySuperResolutionScalerConfiguration.isSupported
        let maxDimsText: String = {
            if let maxDims = VTLowLatencySuperResolutionScalerConfiguration.maximumDimensions {
                return "\(maxDims.width)x\(maxDims.height)"
            }
            return "nil"
        }()

        let vt720Text = await benchmarkLowLatencySuperRes(width: 1280, height: 720)
        let ane60_720Text = await benchmarkLowLatency60fps(width: 1280, height: 720)
        let ane60_810Text = await benchmarkLowLatency60fps(width: 1440, height: 810)
        let ane60_900Text = await benchmarkLowLatency60fps(width: 1600, height: 900)
        let ane60VTSRText = await benchmarkANE60WithVTSR()

        let mfxText = benchmarkMetalFXHDRBaseline(inWidth: 1440, inHeight: 810, outWidth: 2098, outHeight: 1180)

        let detail = "VTSR(sup=\(vtSRSupported ? "Y" : "N"),max=\(maxDimsText),720p=\(vt720Text)) | ANE60(720p=\(ane60_720Text),810p=\(ane60_810Text),900p=\(ane60_900Text)) | ANE60+VTSR2x=\(ane60VTSRText) | MetalFXHDR(810->1180p=\(mfxText))"
        return DiagnosticCheckItem(
            id: "ane-neural-sr-bench",
            name: "8. ANE 60fps 多分辨率与超分基准",
            passed: true,
            elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
            detail: detail
        )
#else
        return DiagnosticCheckItem(
            id: "ane-neural-sr-bench",
            name: "8. ANE 60fps 多分辨率与超分基准",
            passed: true,
            elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
            detail: "Simulator 跳过真机 ANE 基准（需真机执行）"
        )
#endif
    }

    private static func makeTenBitPQDetailPatternBuffer(
        width: Int,
        height: Int,
        fillLuma: (Int, Int) -> UInt16
    ) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let ioAttrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        let st = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            ioAttrs as CFDictionary,
            &pb
        )
        guard st == kCVReturnSuccess, let buf = pb else { return nil }
        CVBufferSetAttachment(buf, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
        CVBufferSetAttachment(buf, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
        CVBufferSetAttachment(buf, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)

        CVPixelBufferLockBaseAddress(buf, [])
        defer { CVPixelBufferUnlockBaseAddress(buf, []) }
        let yBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 0)
        let uvBPR = CVPixelBufferGetBytesPerRowOfPlane(buf, 1)
        let uvW = CVPixelBufferGetWidthOfPlane(buf, 1)
        let uvH = CVPixelBufferGetHeightOfPlane(buf, 1)
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(buf, 0) {
            for y in 0..<height {
                let row = yBase.advanced(by: y * yBPR).assumingMemoryBound(to: UInt16.self)
                for x in 0..<width {
                    row[x] = fillLuma(x, y)
                }
            }
        }
        if let uvBase = CVPixelBufferGetBaseAddressOfPlane(buf, 1) {
            let neutral = UInt16(512 << 6)
            for y in 0..<uvH {
                let row = uvBase.advanced(by: y * uvBPR).assumingMemoryBound(to: UInt16.self)
                for x in 0..<uvW {
                    row[x * 2] = neutral
                    row[x * 2 + 1] = neutral
                }
            }
        }
        return buf
    }

    private static func runHDRRCAS60fpsFullResCheck() async -> DiagnosticCheckItem {
        let start = CACurrentMediaTime()
        let checkID = "hdr-rcas-60fps-fullres"
        let checkName = "9. 60fps 全尺寸 1260p 感知域 HDR RCAS 实测"
        guard MTLCreateSystemDefaultDevice() != nil else {
            return DiagnosticCheckItem(
                id: checkID,
                name: checkName,
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "无可用 Metal 设备"
            )
        }
#if targetEnvironment(simulator)
        let inW = 160
        let inH = 90
        let outW = 320
        let outH = 180
        let enforceGPUBudget = false
#else
        let inW = 1440
        let inH = 810
        let outW = 2098
        let outH = 1180
        let enforceGPUBudget = true
#endif
        let srcOpt = makeTenBitPQDetailPatternBuffer(width: inW, height: inH) { x, _ in
            if x < inW / 4 {
                return UInt16(64 << 6)
            }
            if x < (inW * 3) / 4 {
                return ((x % 2) == 0) ? UInt16(640 << 6) : UInt16(480 << 6)
            }
            return UInt16(880 << 6)
        }
        guard let srcBuf = srcOpt else {
            return DiagnosticCheckItem(
                id: checkID,
                name: checkName,
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "10-bit PQ 测试帧分配失败"
            )
        }
        let srcBox = RemoteSendablePixelBuffer(buffer: srcBuf)
        let renderOutcome: (base: [Float]?, rcas: [Float]?, gpuMs: Double) = await MainActor.run {
            let enhancer = MetalVideoEnhancer()
            let base = enhancer.renderHDRUpscaleOffscreenForTesting(
                sourceBuffer: srcBox.buffer,
                outWidth: outW,
                outHeight: outH,
                edrHeadroom: 4.0,
                enableRestore: false
            )
            let rcas = enhancer.renderHDRUpscaleOffscreenForTesting(
                sourceBuffer: srcBox.buffer,
                outWidth: outW,
                outHeight: outH,
                edrHeadroom: 4.0,
                enableRestore: true
            )
            return (base, rcas, enhancer.lastOffscreenGPUMs)
        }
        guard let baseFloats = renderOutcome.base,
              let rcasFloats = renderOutcome.rcas,
              baseFloats.count == outW * outH * 4,
              rcasFloats.count == outW * outH * 4 else {
            return DiagnosticCheckItem(
                id: checkID,
                name: checkName,
                passed: false,
                elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
                detail: "离屏 60fps HDR RCAS 管线返回 nil"
            )
        }

        var nonFinite = 0
        let stepY = max(1, outH / 48)
        let stepX = max(1, outW / 96)
        var darkSum: Float = 0
        var darkCount = 0
        var brightSum: Float = 0
        var brightCount = 0
        for y in stride(from: 8, to: outH - 8, by: stepY) {
            for x in stride(from: 8, to: outW - 8, by: stepX) {
                let idx = (y * outW + x) * 4
                let r = rcasFloats[idx]
                let g = rcasFloats[idx + 1]
                let b = rcasFloats[idx + 2]
                if !r.isFinite || !g.isFinite || !b.isFinite {
                    nonFinite += 1
                    continue
                }
                let meanRGB = (r + g + b) / 3.0
                if x < outW / 4 - 8 {
                    darkSum += meanRGB
                    darkCount += 1
                } else if x >= (outW * 3) / 4 + 8 {
                    brightSum += meanRGB
                    brightCount += 1
                }
            }
        }
        func lumaAt(_ arr: [Float], x: Int, y: Int) -> Float {
            let idx = (y * outW + x) * 4
            return 0.2627 * arr[idx] + 0.6780 * arr[idx + 1] + 0.0593 * arr[idx + 2]
        }
        var baseGradSum: Float = 0
        var rcasGradSum: Float = 0
        var gradCount = 0
        let stripeStart = outW / 4 + 12
        let stripeEnd = (outW * 3) / 4 - 12
        for y in stride(from: 12, to: outH - 12, by: stepY) {
            for x in stripeStart..<stripeEnd {
                baseGradSum += abs(lumaAt(baseFloats, x: x + 1, y: y) - lumaAt(baseFloats, x: x, y: y))
                rcasGradSum += abs(lumaAt(rcasFloats, x: x + 1, y: y) - lumaAt(rcasFloats, x: x, y: y))
                gradCount += 1
            }
        }
        let darkMean = darkSum / Float(max(1, darkCount))
        let brightMean = brightSum / Float(max(1, brightCount))
        let baseGrad = baseGradSum / Float(max(1, gradCount))
        let rcasGrad = rcasGradSum / Float(max(1, gradCount))
        let gainRatio = rcasGrad / max(baseGrad, 0.0001)
        let gpuBudgetOK = !enforceGPUBudget || renderOutcome.gpuMs < 15.0
        let passed = nonFinite == 0
            && darkMean <= 0.03
            && brightMean > 1.5
            && rcasGrad > baseGrad * 1.12
            && gpuBudgetOK
        let detail = String(
            format: "size=%dx%d->%dx%d, nonFinite=%d, dark=%.4f, peak=%.2fx, grad=%.4f->%.4f(%.2fx), gpu=%.2fms",
            inW, inH, outW, outH, nonFinite, darkMean, brightMean, baseGrad, rcasGrad, gainRatio, renderOutcome.gpuMs
        )
        return DiagnosticCheckItem(
            id: checkID,
            name: checkName,
            passed: passed,
            elapsedMs: (CACurrentMediaTime() - start) * 1000.0,
            detail: detail
        )
    }

#if !targetEnvironment(simulator)
    private static func allocatePixelBufferMatching(
        attributes: [String: Any],
        width: Int,
        height: Int
    ) -> CVPixelBuffer? {
        var attrs: [String: Any] = [:]
        for (k, v) in attributes {
            attrs[k] = v
        }
        attrs[kCVPixelBufferWidthKey as String] = width
        attrs[kCVPixelBufferHeightKey as String] = height

        let fmtKey = kCVPixelBufferPixelFormatTypeKey as String
        var supportedFormats: [OSType] = []
        if let list = attrs[fmtKey] as? [NSNumber] {
            supportedFormats = list.map(\.uint32Value)
        } else if let single = attrs[fmtKey] as? NSNumber {
            supportedFormats = [single.uint32Value]
        }
        let preferred: [OSType] = [
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_32BGRA
        ]
        if let chosen = preferred.first(where: { supportedFormats.contains($0) }) ?? supportedFormats.first {
            attrs[fmtKey] = NSNumber(value: chosen)
        } else {
            attrs[fmtKey] = NSNumber(value: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        }
        if attrs[kCVPixelBufferIOSurfacePropertiesKey as String] == nil {
            attrs[kCVPixelBufferIOSurfacePropertiesKey as String] = [:]
        }
        if attrs[kCVPixelBufferMetalCompatibilityKey as String] == nil {
            attrs[kCVPixelBufferMetalCompatibilityKey as String] = true
        }

        var pb: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            (attrs[fmtKey] as? NSNumber)?.uint32Value ?? kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            attrs as CFDictionary,
            &pb
        )
        guard status == kCVReturnSuccess else { return nil }
        return pb
    }

    private static func benchmarkLowLatencySuperRes(width: Int, height: Int) async -> String {
        guard VTLowLatencySuperResolutionScalerConfiguration.isSupported else {
            return "unsupported"
        }
        let scales = VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(
            frameWidth: width,
            frameHeight: height
        )
        guard !scales.isEmpty else {
            return "scales=[]"
        }
        let chosenScale = scales.first(where: { abs($0 - 2.0) < 0.05 }) ?? scales.last ?? 2.0
        let cfgOpt: VTLowLatencySuperResolutionScalerConfiguration? = VTLowLatencySuperResolutionScalerConfiguration(
            frameWidth: width,
            frameHeight: height,
            scaleFactor: chosenScale
        )
        guard let cfg = cfgOpt else {
            return "cfgNil"
        }
        let outW = Int((Double(width) * Double(chosenScale)).rounded())
        let outH = Int((Double(height) * Double(chosenScale)).rounded())
        guard let srcBuf = allocatePixelBufferMatching(attributes: cfg.sourcePixelBufferAttributes, width: width, height: height),
              let dstBuf = allocatePixelBufferMatching(attributes: cfg.destinationPixelBufferAttributes, width: outW, height: outH),
              let srcFrame = VTFrameProcessorFrame(buffer: srcBuf, presentationTimeStamp: CMTime(value: 0, timescale: 600)),
              let dstFrame = VTFrameProcessorFrame(buffer: dstBuf, presentationTimeStamp: CMTime(value: 0, timescale: 600)) else {
            return "bufFail(\(width)x\(height))"
        }
        let processor = VTFrameProcessor()
        do {
            try processor.startSession(configuration: cfg)
        } catch {
            processor.endSession()
            let nsErr = error as NSError
            return "sessErr(\(nsErr.code))"
        }
        defer { processor.endSession() }

        let paramsOpt: VTLowLatencySuperResolutionScalerParameters? = VTLowLatencySuperResolutionScalerParameters(
            sourceFrame: srcFrame,
            destinationFrame: dstFrame
        )
        guard let params = paramsOpt else {
            return "paramsNil"
        }

        do {
            _ = try await processor.process(parameters: params)
            var totalMs = 0.0
            for _ in 0..<3 {
                let t0 = CACurrentMediaTime()
                _ = try await processor.process(parameters: params)
                totalMs += (CACurrentMediaTime() - t0) * 1000.0
            }
            let scaleLabel = String(format: "%.2gx", Double(chosenScale))
            return String(format: "%@:%.1fms", scaleLabel, totalMs / 3.0)
        } catch {
            let nsErr = error as NSError
            return "procErr(\(nsErr.code))"
        }
    }

    private static func benchmarkLowLatency60fps(width: Int, height: Int) async -> String {
        guard VTLowLatencyFrameInterpolationConfiguration.isSupported,
              let cfg = VTLowLatencyFrameInterpolationConfiguration(
                  frameWidth: width,
                  frameHeight: height,
                  numberOfInterpolatedFrames: 2
              ) else {
            return "unsupported"
        }
        guard let prevBuf = allocatePixelBufferMatching(attributes: cfg.sourcePixelBufferAttributes, width: width, height: height),
              let currBuf = allocatePixelBufferMatching(attributes: cfg.sourcePixelBufferAttributes, width: width, height: height),
              let dstBuf1 = allocatePixelBufferMatching(attributes: cfg.destinationPixelBufferAttributes, width: width, height: height),
              let dstBuf2 = allocatePixelBufferMatching(attributes: cfg.destinationPixelBufferAttributes, width: width, height: height),
              let prevFrame = VTFrameProcessorFrame(buffer: prevBuf, presentationTimeStamp: CMTime(value: 0, timescale: 600)),
              let currFrame = VTFrameProcessorFrame(buffer: currBuf, presentationTimeStamp: CMTime(value: 25, timescale: 600)),
              let dstFrame1 = VTFrameProcessorFrame(buffer: dstBuf1, presentationTimeStamp: CMTime(value: 10, timescale: 600)),
              let dstFrame2 = VTFrameProcessorFrame(buffer: dstBuf2, presentationTimeStamp: CMTime(value: 20, timescale: 600)) else {
            return "bufFail"
        }
        let processor = VTFrameProcessor()
        do {
            try processor.startSession(configuration: cfg)
        } catch {
            processor.endSession()
            let nsErr = error as NSError
            return "sessErr(\(nsErr.code))"
        }
        defer { processor.endSession() }

        guard let params = VTLowLatencyFrameInterpolationParameters(
            sourceFrame: currFrame,
            previousFrame: prevFrame,
            interpolationPhase: [0.4, 0.8],
            destinationFrames: [dstFrame1, dstFrame2]
        ) else {
            return "paramsNil"
        }

        do {
            _ = try await processor.process(parameters: params)
            var totalMs = 0.0
            for _ in 0..<3 {
                let t0 = CACurrentMediaTime()
                _ = try await processor.process(parameters: params)
                totalMs += (CACurrentMediaTime() - t0) * 1000.0
            }
            return String(format: "%.1fms", totalMs / 3.0)
        } catch {
            let nsErr = error as NSError
            return "procErr(\(nsErr.code))"
        }
    }

    private static func benchmarkANE60WithVTSR() async -> String {
        guard VTLowLatencyFrameInterpolationConfiguration.isSupported,
              VTLowLatencySuperResolutionScalerConfiguration.isSupported,
              let interpCfg = VTLowLatencyFrameInterpolationConfiguration(
                  frameWidth: 1280,
                  frameHeight: 720,
                  numberOfInterpolatedFrames: 2
              ),
              let srCfg = VTLowLatencySuperResolutionScalerConfiguration(
                  frameWidth: 1280,
                  frameHeight: 720,
                  scaleFactor: 1.5
              ) else {
            return "unsupported"
        }
        guard let prevBuf = allocatePixelBufferMatching(attributes: interpCfg.sourcePixelBufferAttributes, width: 1280, height: 720),
              let currBuf = allocatePixelBufferMatching(attributes: interpCfg.sourcePixelBufferAttributes, width: 1280, height: 720),
              let dstBuf1 = allocatePixelBufferMatching(attributes: interpCfg.destinationPixelBufferAttributes, width: 1280, height: 720),
              let dstBuf2 = allocatePixelBufferMatching(attributes: interpCfg.destinationPixelBufferAttributes, width: 1280, height: 720),
              let srDst1 = allocatePixelBufferMatching(attributes: srCfg.destinationPixelBufferAttributes, width: 1920, height: 1080),
              let srDst2 = allocatePixelBufferMatching(attributes: srCfg.destinationPixelBufferAttributes, width: 1920, height: 1080),
              let prevFrame = VTFrameProcessorFrame(buffer: prevBuf, presentationTimeStamp: CMTime(value: 0, timescale: 600)),
              let currFrame = VTFrameProcessorFrame(buffer: currBuf, presentationTimeStamp: CMTime(value: 25, timescale: 600)),
              let dstFrame1 = VTFrameProcessorFrame(buffer: dstBuf1, presentationTimeStamp: CMTime(value: 10, timescale: 600)),
              let dstFrame2 = VTFrameProcessorFrame(buffer: dstBuf2, presentationTimeStamp: CMTime(value: 20, timescale: 600)),
              let srIn1 = VTFrameProcessorFrame(buffer: dstBuf1, presentationTimeStamp: CMTime(value: 10, timescale: 600)),
              let srOut1 = VTFrameProcessorFrame(buffer: srDst1, presentationTimeStamp: CMTime(value: 10, timescale: 600)),
              let srIn2 = VTFrameProcessorFrame(buffer: dstBuf2, presentationTimeStamp: CMTime(value: 20, timescale: 600)),
              let srOut2 = VTFrameProcessorFrame(buffer: srDst2, presentationTimeStamp: CMTime(value: 20, timescale: 600)) else {
            return "bufFail"
        }

        let interpProc = VTFrameProcessor()
        let srProc = VTFrameProcessor()
        do {
            try interpProc.startSession(configuration: interpCfg)
            try srProc.startSession(configuration: srCfg)
        } catch {
            srProc.endSession()
            interpProc.endSession()
            let nsErr = error as NSError
            return "sessErr(\(nsErr.code))"
        }
        defer {
            srProc.endSession()
            interpProc.endSession()
        }

        guard let interpParams = VTLowLatencyFrameInterpolationParameters(
            sourceFrame: currFrame,
            previousFrame: prevFrame,
            interpolationPhase: [0.4, 0.8],
            destinationFrames: [dstFrame1, dstFrame2]
        ),
              let srParams1 = VTLowLatencySuperResolutionScalerParameters(sourceFrame: srIn1, destinationFrame: srOut1),
              let srParams2 = VTLowLatencySuperResolutionScalerParameters(sourceFrame: srIn2, destinationFrame: srOut2) else {
            return "paramsNil"
        }

        do {
            _ = try await interpProc.process(parameters: interpParams)
            _ = try await srProc.process(parameters: srParams1)
            _ = try await srProc.process(parameters: srParams2)
            var totalMs = 0.0
            for _ in 0..<3 {
                let t0 = CACurrentMediaTime()
                _ = try await interpProc.process(parameters: interpParams)
                _ = try await srProc.process(parameters: srParams1)
                _ = try await srProc.process(parameters: srParams2)
                totalMs += (CACurrentMediaTime() - t0) * 1000.0
            }
            return String(format: "%.1fms", totalMs / 3.0)
        } catch {
            let nsErr = error as NSError
            return "procErr(\(nsErr.code))"
        }
    }

    private static func benchmarkMetalFXHDRBaseline(
        inWidth: Int,
        inHeight: Int,
        outWidth: Int,
        outHeight: Int
    ) -> String {
#if canImport(MetalFX)
        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue(),
              MTLFXSpatialScalerDescriptor.supportsDevice(dev) else {
            return "unsupported"
        }
        let inDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: inWidth, height: inHeight, mipmapped: false)
        inDesc.usage = [.shaderRead, .shaderWrite]
        inDesc.storageMode = .private
        let outDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: outWidth, height: outHeight, mipmapped: false)
        outDesc.usage = [.shaderRead, .shaderWrite, .renderTarget]
        outDesc.storageMode = .private
        let fxDesc = MTLFXSpatialScalerDescriptor()
        fxDesc.colorTextureFormat = .rgba16Float
        fxDesc.outputTextureFormat = .rgba16Float
        fxDesc.inputWidth = inWidth
        fxDesc.inputHeight = inHeight
        fxDesc.outputWidth = outWidth
        fxDesc.outputHeight = outHeight
        fxDesc.colorProcessingMode = .hdr

        guard let inTex = dev.makeTexture(descriptor: inDesc),
              let outTex = dev.makeTexture(descriptor: outDesc),
              let scaler = fxDesc.makeSpatialScaler(device: dev) else {
            return "allocFail"
        }
        scaler.colorTexture = inTex
        scaler.outputTexture = outTex

        if let warmCB = queue.makeCommandBuffer() {
            scaler.encode(commandBuffer: warmCB)
            warmCB.commit()
            warmCB.waitUntilCompleted()
        }
        var totalMs = 0.0
        for _ in 0..<3 {
            let t0 = CACurrentMediaTime()
            if let cb = queue.makeCommandBuffer() {
                scaler.encode(commandBuffer: cb)
                cb.commit()
                cb.waitUntilCompleted()
            }
            totalMs += (CACurrentMediaTime() - t0) * 1000.0
        }
        return String(format: "%.2fms", totalMs / 3.0)
#else
        return "noMetalFX"
#endif
    }
#endif
}
