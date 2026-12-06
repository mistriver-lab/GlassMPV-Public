import CoreGraphics
import CoreVideo
import Foundation
import UIKit

struct PiPSubtitleSnapshot: Sendable {
    let lines: [String]
    let bitmap: FFmpegSubtitleBitmapFrame?
    let style: SubtitleStyleSettings

    var hasContent: Bool {
        !lines.isEmpty || bitmap != nil
    }
}

/// 画中画 (AVSampleBufferDisplayLayer) 专用纯 CPU 字幕合成器：
/// 在后台/小窗停用 Metal 期间，将缓存好的高对比度字幕条直接微成本合成进 CVPixelBuffer（零后台 GPU 崩溃风险，兼容 NV12 / P010 HDR / BGRA）。
final class PiPSubtitleCompositor: @unchecked Sendable {
    private struct TextCacheKey: Equatable {
        let lines: [String]
        let videoWidth: Int
        let videoHeight: Int
        let colorPreset: SubtitleColorPreset
        let fontDesign: SubtitleFontDesign
        let fontSize: Double
        let bilingualHierarchy: Bool
    }

    private struct CachedOverlay {
        let rgba: [UInt8]
        let width: Int
        let height: Int
        let destX: Int
        let destY: Int
        let activeRowStart: Int
        let activeRowEnd: Int
        let activeColStart: Int
        let activeColEnd: Int
    }

    private var cachedTextKey: TextCacheKey?
    private var cachedTextOverlay: CachedOverlay?
    private var cachedBitmapKey: String?
    private var cachedBitmapOverlay: CachedOverlay?

    private var poolSignature: String = ""
    private var pixelBufferPool: CVPixelBufferPool?

    nonisolated init() {}

    @MainActor
    func releaseResources() {
        cachedTextKey = nil
        cachedTextOverlay = nil
        cachedBitmapKey = nil
        cachedBitmapOverlay = nil
        poolSignature = ""
        pixelBufferPool = nil
    }

    @MainActor
    func compositeIfNeeded(
        sourceBuffer: CVPixelBuffer,
        snapshot: PiPSubtitleSnapshot?
    ) -> CVPixelBuffer {
        guard let snapshot, snapshot.hasContent else {
            return sourceBuffer
        }
        let width = CVPixelBufferGetWidth(sourceBuffer)
        let height = CVPixelBufferGetHeight(sourceBuffer)
        guard width >= 64, height >= 64 else {
            return sourceBuffer
        }

        let overlay: CachedOverlay?
        if !snapshot.lines.isEmpty {
            overlay = overlayForText(
                lines: snapshot.lines,
                style: snapshot.style,
                videoWidth: width,
                videoHeight: height
            )
        } else if let bitmap = snapshot.bitmap {
            overlay = overlayForBitmap(bitmap, videoWidth: width, videoHeight: height)
        } else {
            overlay = nil
        }

        guard let overlay,
              overlay.activeRowEnd > overlay.activeRowStart,
              overlay.activeColEnd > overlay.activeColStart else {
            return sourceBuffer
        }

        let pixFmt = CVPixelBufferGetPixelFormatType(sourceBuffer)
        guard Self.isSupportedCompositingFormat(pixFmt),
              let dstBuffer = copyPixelBuffer(sourceBuffer, width: width, height: height, pixelFormat: pixFmt) else {
            return sourceBuffer
        }

        blendOverlay(overlay, onto: dstBuffer, pixelFormat: pixFmt)
        return dstBuffer
    }

    nonisolated static func isSupportedCompositingFormat(_ pixFmt: OSType) -> Bool {
        switch pixFmt {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
             kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
             kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
             kCVPixelFormatType_32BGRA:
            return true
        default:
            return false
        }
    }

    private func overlayForText(
        lines: [String],
        style: SubtitleStyleSettings,
        videoWidth: Int,
        videoHeight: Int
    ) -> CachedOverlay? {
        let key = TextCacheKey(
            lines: lines,
            videoWidth: videoWidth,
            videoHeight: videoHeight,
            colorPreset: style.colorPreset,
            fontDesign: style.fontDesign,
            fontSize: style.fontSize,
            bilingualHierarchy: style.bilingualHierarchy
        )
        if cachedTextKey == key, let cachedTextOverlay {
            return cachedTextOverlay
        }

        let classified = SubtitleTextLayout.classifyLines(lines, bilingualHierarchy: style.bilingualHierarchy)
        guard !classified.isEmpty else { return nil }

        let heightScale = CGFloat(videoHeight) / 720.0
        let widthScale = CGFloat(videoWidth) / 1280.0
        let scale = max(0.85, min(3.0, max(heightScale, widthScale)))
        // 画中画小窗视口小，适度放大并做像素网格锁定以保持清晰锐利
        let primarySize = max(28.0, min(50.0, CGFloat(style.fontSize) * 1.92)) * scale
        let secondarySize = primarySize * 0.78

        let uiColor: UIColor
        switch style.colorPreset {
        case .softWhite: uiColor = UIColor(white: 0.96, alpha: 1.0)
        case .pureWhite: uiColor = UIColor(white: 1.0, alpha: 1.0)
        case .yellow: uiColor = UIColor(red: 1.0, green: 0.92, blue: 0.48, alpha: 1.0)
        case .cyan: uiColor = UIColor(red: 0.62, green: 0.94, blue: 1.0, alpha: 1.0)
        }

        let maxBoxWidth = CGFloat(videoWidth) * 0.88
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = 3.0 * scale

        var builtBlocks: [(attr: NSAttributedString, size: CGSize)] = []
        var maxLineWidth: CGFloat = 0
        var totalTextHeight: CGFloat = 0
        let blockSpacing = 3.0 * scale

        for item in classified.prefix(4) {
            let ptSize = item.isSecondary ? secondarySize : primarySize
            let weight: UIFont.Weight = item.isSecondary ? .medium : .bold
            let font: UIFont
            switch style.fontDesign {
            case .sans:
                font = UIFont.systemFont(ofSize: ptSize, weight: weight)
            case .rounded:
                let base = UIFont.systemFont(ofSize: ptSize, weight: weight)
                if let desc = base.fontDescriptor.withDesign(.rounded) {
                    font = UIFont(descriptor: desc, size: ptSize)
                } else {
                    font = base
                }
            case .serif:
                let base = UIFont.systemFont(ofSize: ptSize, weight: weight)
                if let desc = base.fontDescriptor.withDesign(.serif) {
                    font = UIFont(descriptor: desc, size: ptSize)
                } else {
                    font = base
                }
            }
            let fgColor = item.isSecondary ? uiColor.withAlphaComponent(0.95) : uiColor
            let textShadow = NSShadow()
            textShadow.shadowColor = UIColor(white: 0.0, alpha: 0.92)
            textShadow.shadowOffset = CGSize(width: 0, height: max(1.0, 1.2 * scale))
            textShadow.shadowBlurRadius = max(1.5, 2.2 * scale)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: fgColor,
                .strokeColor: UIColor(white: 0.0, alpha: 0.92),
                .strokeWidth: -1.8,
                .shadow: textShadow,
                .paragraphStyle: paragraph
            ]
            let attrStr = NSAttributedString(string: item.text, attributes: attrs)
            let measured = attrStr.boundingRect(
                with: CGSize(width: maxBoxWidth - 28 * scale, height: CGFloat(videoHeight) * 0.32),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                context: nil
            ).integral.size
            if measured.width > 0 && measured.height > 0 {
                builtBlocks.append((attrStr, measured))
                maxLineWidth = max(maxLineWidth, measured.width)
                totalTextHeight += measured.height + (builtBlocks.count > 1 ? blockSpacing : 0)
            }
        }
        guard !builtBlocks.isEmpty else { return nil }

        let padX = 16.0 * scale
        let padY = 8.0 * scale
        let stripW = min(videoWidth, max(32, Int(ceil(maxLineWidth + padX * 2)) & ~1))
        let stripH = min(videoHeight / 2, max(24, Int(ceil(totalTextHeight + padY * 2)) & ~1))
        let bottomMargin = max(16, Int((CGFloat(videoHeight) * 0.055).rounded())) & ~1
        let destX = max(0, ((videoWidth - stripW) / 2) & ~1)
        let destY = max(0, (videoHeight - stripH - bottomMargin) & ~1)

        var rgba = [UInt8](repeating: 0, count: stripW * stripH * 4)
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let drew = rgba.withUnsafeMutableBytes { rawPtr -> Bool in
            guard let ctx = CGContext(
                data: rawPtr.baseAddress,
                width: stripW,
                height: stripH,
                bitsPerComponent: 8,
                bytesPerRow: stripW * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: bitmapInfo
            ) else {
                return false
            }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setAllowsFontSmoothing(true)
            ctx.setAllowsFontSubpixelPositioning(true)
            ctx.translateBy(x: 0, y: CGFloat(stripH))
            ctx.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(ctx)
            defer { UIGraphicsPopContext() }

            let pillRect = CGRect(x: 0, y: 0, width: stripW, height: stripH)
            UIColor(white: 0.0, alpha: 0.74).setFill()
            UIBezierPath(roundedRect: pillRect, cornerRadius: 9.0 * scale).fill()

            var cursorY = padY
            for block in builtBlocks {
                let drawRect = CGRect(
                    x: (CGFloat(stripW) - block.size.width) * 0.5,
                    y: cursorY,
                    width: block.size.width,
                    height: block.size.height
                )
                block.attr.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
                cursorY += block.size.height + blockSpacing
            }
            return true
        }
        guard drew else { return nil }

        let overlay = buildTrimmedOverlay(rgba: rgba, width: stripW, height: stripH, destX: destX, destY: destY)
        cachedTextKey = key
        cachedTextOverlay = overlay
        return overlay
    }

    private func overlayForBitmap(
        _ bitmap: FFmpegSubtitleBitmapFrame,
        videoWidth: Int,
        videoHeight: Int
    ) -> CachedOverlay? {
        let key = "\(bitmap.startTime):\(bitmap.x):\(bitmap.y):\(bitmap.width)x\(bitmap.height):\(videoWidth)x\(videoHeight)"
        if cachedBitmapKey == key, let cachedBitmapOverlay {
            return cachedBitmapOverlay
        }
        let cw = max(1, bitmap.canvasWidth)
        let ch = max(1, bitmap.canvasHeight)
        let scaleX = Double(videoWidth) / Double(cw)
        let scaleY = Double(videoHeight) / Double(ch)
        let minBoost = (videoWidth <= 1280 && bitmap.height < 110) ? 1.15 : 1.0
        let dstW = max(2, min(videoWidth, Int((Double(bitmap.width) * scaleX * minBoost).rounded()) & ~1))
        let dstH = max(2, min(videoHeight / 2, Int((Double(bitmap.height) * scaleY * minBoost).rounded()) & ~1))
        let rawCenterX = (Double(bitmap.x) + Double(bitmap.width) * 0.5) * scaleX
        let rawCenterY = (Double(bitmap.y) + Double(bitmap.height) * 0.5) * scaleY
        let dstX = max(0, min(videoWidth - dstW, Int((rawCenterX - Double(dstW) * 0.5).rounded()) & ~1))
        let dstY = max(0, min(videoHeight - dstH, Int((rawCenterY - Double(dstH) * 0.5).rounded()) & ~1))

        let srcData = bitmap.rgbaData
        guard srcData.count >= bitmap.width * bitmap.height * 4 else { return nil }
        let srcBitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.last.rawValue
        guard let provider = CGDataProvider(data: srcData as CFData),
              let srcCGImage = CGImage(
                  width: bitmap.width,
                  height: bitmap.height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: bitmap.width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: srcBitmapInfo),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else {
            return nil
        }

        var rgba = [UInt8](repeating: 0, count: dstW * dstH * 4)
        let dstBitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let ok = rgba.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: dstW,
                height: dstH,
                bitsPerComponent: 8,
                bytesPerRow: dstW * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: dstBitmapInfo
            ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.draw(srcCGImage, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
            return true
        }
        guard ok else { return nil }

        let overlay = buildTrimmedOverlay(rgba: rgba, width: dstW, height: dstH, destX: dstX, destY: dstY)
        cachedBitmapKey = key
        cachedBitmapOverlay = overlay
        return overlay
    }

    private func buildTrimmedOverlay(
        rgba: [UInt8],
        width: Int,
        height: Int,
        destX: Int,
        destY: Int
    ) -> CachedOverlay {
        var minR = height
        var maxR = 0
        var minC = width
        var maxC = 0
        for row in 0..<height {
            let rowBase = row * width * 4
            for col in 0..<width where rgba[rowBase + col * 4 + 3] > 2 {
                if row < minR { minR = row }
                if row + 1 > maxR { maxR = row + 1 }
                if col < minC { minC = col }
                if col + 1 > maxC { maxC = col + 1 }
            }
        }
        return CachedOverlay(
            rgba: rgba,
            width: width,
            height: height,
            destX: destX,
            destY: destY,
            activeRowStart: minR < maxR ? minR : 0,
            activeRowEnd: minR < maxR ? maxR : 0,
            activeColStart: minC < maxC ? minC : 0,
            activeColEnd: minC < maxC ? maxC : 0
        )
    }

    private func copyPixelBuffer(
        _ sourceBuffer: CVPixelBuffer,
        width: Int,
        height: Int,
        pixelFormat: OSType
    ) -> CVPixelBuffer? {
        let sig = "\(width)x\(height):\(pixelFormat)"
        if sig != poolSignature || pixelBufferPool == nil {
            let poolAttrs: [String: Any] = [kCVPixelBufferPoolMinimumBufferCountKey as String: 2]
            let bufferAttrs: [String: Any] = [
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferPixelFormatTypeKey as String: NSNumber(value: pixelFormat),
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            var pool: CVPixelBufferPool?
            let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, bufferAttrs as CFDictionary, &pool)
            guard status == kCVReturnSuccess, let pool else { return nil }
            pixelBufferPool = pool
            poolSignature = sig
        }

        guard let pixelBufferPool else { return nil }
        var dstOpt: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pixelBufferPool, &dstOpt) == kCVReturnSuccess,
              let dstBuffer = dstOpt else {
            return nil
        }

        CVPixelBufferLockBaseAddress(sourceBuffer, .readOnly)
        CVPixelBufferLockBaseAddress(dstBuffer, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dstBuffer, [])
            CVPixelBufferUnlockBaseAddress(sourceBuffer, .readOnly)
        }

        let planeCount = CVPixelBufferGetPlaneCount(sourceBuffer)
        if planeCount == 0 {
            if let sBase = CVPixelBufferGetBaseAddress(sourceBuffer),
               let dBase = CVPixelBufferGetBaseAddress(dstBuffer) {
                let sStride = CVPixelBufferGetBytesPerRow(sourceBuffer)
                let dStride = CVPixelBufferGetBytesPerRow(dstBuffer)
                let h = CVPixelBufferGetHeight(sourceBuffer)
                copyPlaneBytes(src: sBase, srcStride: sStride, dst: dBase, dstStride: dStride, height: h)
            }
        } else {
            for p in 0..<planeCount {
                guard let sBase = CVPixelBufferGetBaseAddressOfPlane(sourceBuffer, p),
                      let dBase = CVPixelBufferGetBaseAddressOfPlane(dstBuffer, p) else {
                    continue
                }
                let sStride = CVPixelBufferGetBytesPerRowOfPlane(sourceBuffer, p)
                let dStride = CVPixelBufferGetBytesPerRowOfPlane(dstBuffer, p)
                let h = CVPixelBufferGetHeightOfPlane(sourceBuffer, p)
                copyPlaneBytes(src: sBase, srcStride: sStride, dst: dBase, dstStride: dStride, height: h)
            }
        }

        CVBufferPropagateAttachments(sourceBuffer, dstBuffer)
        return dstBuffer
    }

    private func copyPlaneBytes(
        src: UnsafeMutableRawPointer,
        srcStride: Int,
        dst: UnsafeMutableRawPointer,
        dstStride: Int,
        height: Int
    ) {
        if srcStride == dstStride {
            memcpy(dst, src, srcStride * height)
            return
        }
        let copyStride = min(srcStride, dstStride)
        for row in 0..<height {
            memcpy(dst.advanced(by: row * dstStride), src.advanced(by: row * srcStride), copyStride)
        }
    }

    private func blendOverlay(_ overlay: CachedOverlay, onto dstBuffer: CVPixelBuffer, pixelFormat: OSType) {
        CVPixelBufferLockBaseAddress(dstBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(dstBuffer, []) }

        let bufW = CVPixelBufferGetWidth(dstBuffer)
        let bufH = CVPixelBufferGetHeight(dstBuffer)
        let maxRow = min(overlay.activeRowEnd, bufH - overlay.destY)
        let maxCol = min(overlay.activeColEnd, bufW - overlay.destX)
        guard maxRow > overlay.activeRowStart, maxCol > overlay.activeColStart else { return }

        if pixelFormat == kCVPixelFormatType_32BGRA {
            guard let base = CVPixelBufferGetBaseAddress(dstBuffer)?.assumingMemoryBound(to: UInt8.self) else { return }
            let stride = CVPixelBufferGetBytesPerRow(dstBuffer)
            for r in overlay.activeRowStart..<maxRow {
                let dstRow = (overlay.destY + r) * stride
                let srcRow = r * overlay.width * 4
                for c in overlay.activeColStart..<maxCol {
                    let sIdx = srcRow + c * 4
                    let a = Int(overlay.rgba[sIdx + 3])
                    guard a > 2 else { continue }
                    let invA = 255 - a
                    let dIdx = dstRow + (overlay.destX + c) * 4
                    base[dIdx]     = UInt8(min(255, (Int(base[dIdx])     * invA + Int(overlay.rgba[sIdx + 2]) * 255) / 255))
                    base[dIdx + 1] = UInt8(min(255, (Int(base[dIdx + 1]) * invA + Int(overlay.rgba[sIdx + 1]) * 255) / 255))
                    base[dIdx + 2] = UInt8(min(255, (Int(base[dIdx + 2]) * invA + Int(overlay.rgba[sIdx])     * 255) / 255))
                }
            }
            return
        }

        let is10Bit = (pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            || pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange)
        let isFullRange = (pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            || pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange)
        let (transferKind, matrixKind) = PiPColorSpaceTransfer.resolveColorProfile(for: dstBuffer, is10Bit: is10Bit)
        let lut = PiPColorSpaceTransfer.transferLUT(for: transferKind)

        guard let yRaw = CVPixelBufferGetBaseAddressOfPlane(dstBuffer, 0),
              let uvRaw = CVPixelBufferGetBaseAddressOfPlane(dstBuffer, 1) else {
            return
        }
        let yStride = CVPixelBufferGetBytesPerRowOfPlane(dstBuffer, 0)
        let uvStride = CVPixelBufferGetBytesPerRowOfPlane(dstBuffer, 1)

        if !is10Bit {
            let yPtr = yRaw.assumingMemoryBound(to: UInt8.self)
            let uvPtr = uvRaw.assumingMemoryBound(to: UInt8.self)
            for r in overlay.activeRowStart..<maxRow {
                let py = overlay.destY + r
                let yRowOff = py * yStride
                let srcRow = r * overlay.width * 4
                for c in overlay.activeColStart..<maxCol {
                    let sIdx = srcRow + c * 4
                    let a = Int(overlay.rgba[sIdx + 3])
                    guard a > 2 else { continue }
                    let px = overlay.destX + c
                    let ycbcr = PiPColorSpaceTransfer.convertRGBAToYCbCr8(
                        rPM: Int(overlay.rgba[sIdx]), gPM: Int(overlay.rgba[sIdx + 1]), bPM: Int(overlay.rgba[sIdx + 2]), a: a,
                        isFullRange: isFullRange, lut: lut, matrix: matrixKind
                    )
                    let invA = 255 - a
                    let yIdx = yRowOff + px
                    yPtr[yIdx] = UInt8(max(0, min(255, (Int(yPtr[yIdx]) * invA + ycbcr.y * a) / 255)))
                }
            }
            Self.blendChroma8(
                overlay: overlay, uvPtr: uvPtr, uvStride: uvStride,
                maxRow: maxRow, maxCol: maxCol, isFullRange: isFullRange, lut: lut, matrix: matrixKind
            )
        } else {
            let yPtr = yRaw.assumingMemoryBound(to: UInt8.self)
            let uvPtr = uvRaw.assumingMemoryBound(to: UInt8.self)
            for r in overlay.activeRowStart..<maxRow {
                let py = overlay.destY + r
                let yRowPtr = (yPtr + py * yStride).withMemoryRebound(to: UInt16.self, capacity: bufW) { $0 }
                let srcRow = r * overlay.width * 4
                for c in overlay.activeColStart..<maxCol {
                    let sIdx = srcRow + c * 4
                    let a = Int(overlay.rgba[sIdx + 3])
                    guard a > 2 else { continue }
                    let px = overlay.destX + c
                    let ycbcr = PiPColorSpaceTransfer.convertRGBAToYCbCr10(
                        rPM: Int(overlay.rgba[sIdx]), gPM: Int(overlay.rgba[sIdx + 1]), bPM: Int(overlay.rgba[sIdx + 2]), a: a,
                        isFullRange: isFullRange, lut: lut, matrix: matrixKind
                    )
                    let invA = 255 - a
                    let targetY16 = ycbcr.y << 6
                    yRowPtr[px] = UInt16(max(0, min(65535, (Int(yRowPtr[px]) * invA + targetY16 * a) / 255)))
                }
            }
            Self.blendChroma10(
                overlay: overlay, uvPtr: uvPtr, uvStride: uvStride, bufW: bufW,
                maxRow: maxRow, maxCol: maxCol, isFullRange: isFullRange, lut: lut, matrix: matrixKind
            )
        }
    }

    private nonisolated static func sampledQuadRGBA(
        overlay: CachedOverlay, r: Int, c: Int, maxRow: Int, maxCol: Int
    ) -> (rPM: Int, gPM: Int, bPM: Int, a: Int)? {
        var sumR = 0, sumG = 0, sumB = 0, sumA = 0, weight = 0
        let rEnd = min(maxRow, r + 2)
        let cEnd = min(maxCol, c + 2)
        for rr in r..<rEnd {
            let rowOff = rr * overlay.width * 4
            for cc in c..<cEnd {
                let sIdx = rowOff + cc * 4
                let a = Int(overlay.rgba[sIdx + 3])
                guard a > 2 else { continue }
                sumR += Int(overlay.rgba[sIdx])
                sumG += Int(overlay.rgba[sIdx + 1])
                sumB += Int(overlay.rgba[sIdx + 2])
                sumA += a
                weight += 1
            }
        }
        guard weight > 0 else { return nil }
        return (sumR / weight, sumG / weight, sumB / weight, sumA / weight)
    }

    private nonisolated static func blendChroma8(
        overlay: CachedOverlay, uvPtr: UnsafeMutablePointer<UInt8>, uvStride: Int,
        maxRow: Int, maxCol: Int, isFullRange: Bool, lut: [Double]?, matrix: PiPColorSpaceTransfer.MatrixKind
    ) {
        let rStart = overlay.activeRowStart & ~1
        let cStart = overlay.activeColStart & ~1
        var r = rStart
        while r < maxRow {
            let py = overlay.destY + r
            let uvRowOff = (py >> 1) * uvStride
            var c = cStart
            while c < maxCol {
                if let q = sampledQuadRGBA(overlay: overlay, r: r, c: c, maxRow: maxRow, maxCol: maxCol), q.a > 2 {
                    let px = (overlay.destX + c) & ~1
                    let ycbcr = PiPColorSpaceTransfer.convertRGBAToYCbCr8(
                        rPM: q.rPM, gPM: q.gPM, bPM: q.bPM, a: q.a,
                        isFullRange: isFullRange, lut: lut, matrix: matrix
                    )
                    let invA = 255 - q.a
                    let uvIdx = uvRowOff + px
                    uvPtr[uvIdx]     = UInt8(max(0, min(255, (Int(uvPtr[uvIdx])     * invA + ycbcr.u * q.a) / 255)))
                    uvPtr[uvIdx + 1] = UInt8(max(0, min(255, (Int(uvPtr[uvIdx + 1]) * invA + ycbcr.v * q.a) / 255)))
                }
                c += 2
            }
            r += 2
        }
    }

    private nonisolated static func blendChroma10(
        overlay: CachedOverlay, uvPtr: UnsafeMutablePointer<UInt8>, uvStride: Int, bufW: Int,
        maxRow: Int, maxCol: Int, isFullRange: Bool, lut: [Double]?, matrix: PiPColorSpaceTransfer.MatrixKind
    ) {
        let rStart = overlay.activeRowStart & ~1
        let cStart = overlay.activeColStart & ~1
        var r = rStart
        while r < maxRow {
            let py = overlay.destY + r
            let uvRowPtr = (uvPtr + (py >> 1) * uvStride).withMemoryRebound(to: UInt16.self, capacity: bufW) { $0 }
            var c = cStart
            while c < maxCol {
                if let q = sampledQuadRGBA(overlay: overlay, r: r, c: c, maxRow: maxRow, maxCol: maxCol), q.a > 2 {
                    let px = (overlay.destX + c) & ~1
                    let ycbcr = PiPColorSpaceTransfer.convertRGBAToYCbCr10(
                        rPM: q.rPM, gPM: q.gPM, bPM: q.bPM, a: q.a,
                        isFullRange: isFullRange, lut: lut, matrix: matrix
                    )
                    let invA = 255 - q.a
                    let u16 = ycbcr.u << 6
                    let v16 = ycbcr.v << 6
                    uvRowPtr[px]     = UInt16(max(0, min(65535, (Int(uvRowPtr[px])     * invA + u16 * q.a) / 255)))
                    uvRowPtr[px + 1] = UInt16(max(0, min(65535, (Int(uvRowPtr[px + 1]) * invA + v16 * q.a) / 255)))
                }
                c += 2
            }
            r += 2
        }
    }
}
