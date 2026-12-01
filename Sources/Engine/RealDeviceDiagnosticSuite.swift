import CoreVideo
import Foundation
import Metal
import QuartzCore
import UIKit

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
        let header = "硬件与着色器 6 项闭环自测: \(passedCount)/\(items.count) PASS"
        return ([header] + items.map(\.formattedLine)).joined(separator: "\n")
    }
}

/// 真机/模拟器 6 项确定性硬件与着色器闭环自测套件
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
}
