import CoreText
import QuartzCore
import SwiftUI
import UIKit

// MARK: - 60fps Off-Main-Thread Karaoke Line Renderer (Zero SwiftUI Per-Frame Diff)
//
// Replaces SwiftUI `TimelineView` + per-frame `AttributedString` re-typesetting:
// 1. Pre-typesets the line once via CoreText and crops per-word/character glyph tiles.
// 2. Drives reveal progress via a dedicated `CADisplayLink` (30-60fps) reading
//    `AudioPlayerManager.currentTime()` directly, completely decoupled from SwiftUI.
// 3. Computes dirty bounding rects from quantized reveal phases and invalidates
//    only the moving glyphs (`setNeedsDisplay(dirtyRect)`).
// 4. Enables `layer.drawsAsynchronously = true` to offload rasterization off main.

struct KaraokeLineCanvasView: UIViewRepresentable {
    let line: LyricLine
    let nextLineTime: TimeInterval
    let fontSize: CGFloat
    let isPlaying: Bool
    let isUserScrolling: Bool
    let timeProvider: @MainActor () -> TimeInterval

    func makeUIView(context: Context) -> KaraokeLineCanvasUIView {
        let view = KaraokeLineCanvasUIView()
        view.configure(
            line: line,
            nextLineTime: nextLineTime,
            fontSize: fontSize,
            isPlaying: isPlaying,
            isUserScrolling: isUserScrolling,
            timeProvider: timeProvider
        )
        return view
    }

    func updateUIView(_ uiView: KaraokeLineCanvasUIView, context: Context) {
        uiView.configure(
            line: line,
            nextLineTime: nextLineTime,
            fontSize: fontSize,
            isPlaying: isPlaying,
            isUserScrolling: isUserScrolling,
            timeProvider: timeProvider
        )
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: KaraokeLineCanvasUIView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        return KaraokeLineCanvasUIView.measureSize(line: line, fontSize: fontSize, width: width)
    }
}

@MainActor
private final class KaraokeLinkProxy: NSObject {
    weak var owner: KaraokeLineCanvasUIView?
    @objc func tick(_ link: CADisplayLink) { owner?.tick(link) }
}

@MainActor
final class KaraokeLineCanvasUIView: UIView {
    private struct GlyphTile {
        let image: CGImage
        let rect: CGRect
        let startTime: TimeInterval
        let endTime: TimeInterval
        let emphasisStartTime: TimeInterval
        let emphasisEndTime: TimeInterval
        let isLongTone: Bool

        var duration: TimeInterval { max(endTime - startTime, 0.05) }
        var emphasisDuration: TimeInterval { max(emphasisEndTime - emphasisStartTime, 0.05) }

        func reveal(at time: TimeInterval) -> CGFloat {
            if time <= startTime { return 0 }
            if time >= endTime { return 1 }
            return CGFloat(min(max((time - startTime) / duration, 0), 1))
        }

        /// Smooth spring-like rise offset (0...1) while the syllable is actively sung, with staggered long-tone swell.
        func riseProgress(at time: TimeInterval) -> CGFloat {
            let tail: TimeInterval = isLongTone ? 0.38 : 0.24
            if time <= emphasisStartTime || time >= emphasisEndTime + tail { return 0 }
            if time < emphasisEndTime {
                let p = CGFloat(min(max((time - emphasisStartTime) / emphasisDuration, 0), 1))
                // Fast organic attack + gentle hold at peak (Apple Music syllable lift feel)
                let attack = 1.0 - pow(1.0 - min(p * 1.45, 1.0), 3.0)
                let settle = p > 0.72 ? (1.0 - ((p - 0.72) / 0.28) * 0.22) : 1.0
                return attack * settle
            }
            let decay = CGFloat(1.0 - (time - emphasisEndTime) / tail)
            return max(0, decay * decay * 0.78)
        }

        /// Subtle vertical-centered scale expansion (0...1) for Apple Music-style sustained long tones.
        func longToneExpansion(at time: TimeInterval) -> CGFloat {
            guard isLongTone else { return 0 }
            let tail: TimeInterval = 0.40
            if time <= emphasisStartTime || time >= emphasisEndTime + tail { return 0 }
            let strength = min(1.0, CGFloat((emphasisDuration - 0.48) / 0.90))
            guard strength > 0 else { return 0 }
            if time < emphasisEndTime {
                let p = CGFloat(min(max((time - emphasisStartTime) / emphasisDuration, 0), 1))
                return strength * sin(p * .pi)
            }
            let decay = CGFloat(1.0 - (time - emphasisEndTime) / tail)
            return strength * 0.32 * decay * decay
        }

        /// Soft luminous glow envelope emphasized on sustained long-tone syllables (>= 0.65s).
        func glowIntensity(at time: TimeInterval) -> CGFloat {
            let tail: TimeInterval = isLongTone ? 0.44 : 0.20
            if time <= emphasisStartTime || time >= emphasisEndTime + tail { return 0 }
            let baseStrength: CGFloat = isLongTone ? min(1.0, CGFloat((emphasisDuration - 0.45) / 0.9)) : 0.28
            if time < emphasisEndTime {
                let p = CGFloat((time - emphasisStartTime) / emphasisDuration)
                let env = sin(min(p, 1.0) * .pi)
                return baseStrength * (0.35 + 0.65 * env)
            }
            let decay = CGFloat(1.0 - (time - emphasisEndTime) / tail)
            return baseStrength * 0.45 * decay * decay
        }
    }

    private struct LayoutInput: Equatable {
        let lineID: Int
        let text: String
        let wordCount: Int
        let nextLineTime: TimeInterval
        let fontSize: CGFloat
    }

    private static let wipeGradient: CGGradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceGray(),
        colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0)] as CFArray,
        locations: [0, 1]
    )!

    private var currentInput: LayoutInput?
    private var currentLine: LyricLine?
    private var nextLineTime: TimeInterval = 0
    private var fontSize: CGFloat = 28
    private var isPlaying = false
    private var isUserScrolling = false
    private var timeProvider: (@MainActor () -> TimeInterval)?

    private var tiles: [GlyphTile] = []
    private var cachedBounds: CGRect = .zero
    private var cachedScale: CGFloat = 0
    private var lastQuantized: [Int16] = []

    private nonisolated(unsafe) var displayLink: CADisplayLink?
    private let linkProxy = KaraokeLinkProxy()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .topLeft
        // Offload CoreGraphics compositing off the main-thread CA commit path.
        layer.drawsAsynchronously = true
        linkProxy.owner = self

        NotificationCenter.default.addObserver(
            self, selector: #selector(handleBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleActive),
            name: UIApplication.didBecomeActiveNotification, object: nil
        )
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
        displayLink?.invalidate()
    }

    func configure(
        line: LyricLine,
        nextLineTime: TimeInterval,
        fontSize: CGFloat,
        isPlaying: Bool,
        isUserScrolling: Bool,
        timeProvider: @escaping @MainActor () -> TimeInterval
    ) {
        self.timeProvider = timeProvider
        let nextInput = LayoutInput(
            lineID: line.id,
            text: line.text,
            wordCount: line.words.count,
            nextLineTime: nextLineTime,
            fontSize: fontSize
        )
        let layoutChanged = nextInput != currentInput
        if layoutChanged {
            currentInput = nextInput
            currentLine = line
            self.nextLineTime = nextLineTime
            self.fontSize = fontSize
            tiles = []
            cachedBounds = .zero
            lastQuantized = []
        }

        let cadenceChanged = self.isPlaying != isPlaying || self.isUserScrolling != isUserScrolling
        self.isPlaying = isPlaying
        self.isUserScrolling = isUserScrolling

        updateDisplayLink()
        if layoutChanged || cadenceChanged || !isPlaying {
            setNeedsDisplay()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateDisplayLink()
        if window != nil { setNeedsDisplay() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != cachedBounds.size {
            tiles = []
            lastQuantized = []
            setNeedsDisplay()
        }
    }

    private func updateDisplayLink() {
        let shouldRun = window != nil
            && isPlaying
            && !isUserScrolling
            && UIApplication.shared.applicationState != .background
        if shouldRun {
            guard displayLink == nil else { return }
            let link = CADisplayLink(target: linkProxy, selector: #selector(KaraokeLinkProxy.tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    @objc private func handleBackground() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func handleActive() {
        updateDisplayLink()
        setNeedsDisplay()
    }

    fileprivate func tick(_ link: CADisplayLink) {
        guard let timeProvider else { return }
        let now = timeProvider()
        if tiles.isEmpty {
            setNeedsDisplay()
            return
        }
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        if lastQuantized.count != tiles.count {
            lastQuantized = [Int16](repeating: -1, count: tiles.count)
            for i in tiles.indices {
                let rev = Int16((tiles[i].reveal(at: now) * 120).rounded())
                lastQuantized[i] = reduceMotion ? rev : (rev * 32 + Int16((tiles[i].glowIntensity(at: now) * 24).rounded()))
            }
            setNeedsDisplay()
            return
        }
        var dirty = CGRect.null
        for i in tiles.indices {
            let rev = Int16((tiles[i].reveal(at: now) * 120).rounded())
            let q = reduceMotion ? rev : (rev * 32 + Int16((tiles[i].glowIntensity(at: now) * 24).rounded()))
            if q != lastQuantized[i] {
                lastQuantized[i] = q
                let ctRect = tiles[i].rect
                // Convert CoreText bottom-up rect to UIKit top-down rect with glow/rise bleed margin.
                let uiRect = CGRect(
                    x: ctRect.minX - 8,
                    y: bounds.height - ctRect.maxY - 10,
                    width: ctRect.width + 16,
                    height: ctRect.height + 18
                )
                dirty = dirty.union(uiRect)
            }
        }
        if !dirty.isNull {
            // Redraw full single-line canvas to avoid rectangular clipping artifacts from shadow/glow bleed.
            setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(),
              let line = currentLine,
              bounds.width > 0, bounds.height > 0 else { return }
        ctx.clear(rect)

        let scale = max(2, traitCollection.displayScale)
        if tiles.isEmpty || cachedBounds != bounds || cachedScale != scale {
            cachedBounds = bounds
            cachedScale = scale
            tiles = buildTiles(for: line, in: bounds, scale: scale)
        }

        let now = timeProvider?() ?? line.time
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)

        let clip = ctx.boundingBoxOfClipPath
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        for tile in tiles where tile.rect.insetBy(dx: -10, dy: -10).intersects(clip) {
            let reveal = tile.reveal(at: now)
            let rise: CGFloat = reduceMotion ? 0 : tile.riseProgress(at: now) * (tile.isLongTone ? 3.4 : 1.8)
            let expansion: CGFloat = reduceMotion ? 0 : tile.longToneExpansion(at: now) * 0.065
            let glow: CGFloat = reduceMotion ? 0 : tile.glowIntensity(at: now)
            let drawRect = tile.rect.offsetBy(dx: 0, dy: rise)

            ctx.saveGState()
            if expansion > 0.001 {
                let cx = drawRect.midX
                let cy = drawRect.midY
                let s = 1.0 + expansion
                ctx.translateBy(x: cx, y: cy)
                ctx.scaleBy(x: s, y: s)
                ctx.translateBy(x: -cx, y: -cy)
            }

            // Unsung base ink
            ctx.saveGState()
            ctx.setAlpha(0.38)
            ctx.draw(tile.image, in: drawRect)
            ctx.restoreGState()

            if reveal >= 0.999 {
                ctx.saveGState()
                ctx.setAlpha(1.0)
                if glow > 0.04 {
                    ctx.setShadow(
                        offset: .zero,
                        blur: 3.0 + glow * 4.2,
                        color: CGColor(gray: 1.0, alpha: min(0.38, 0.12 + glow * 0.26))
                    )
                }
                ctx.draw(tile.image, in: drawRect)
                ctx.restoreGState()
            } else if reveal > 0.001 {
                ctx.saveGState()
                ctx.setAlpha(1.0)
                if glow > 0.04 {
                    ctx.setShadow(
                        offset: .zero,
                        blur: 2.4 + glow * 3.5,
                        color: CGColor(gray: 1.0, alpha: min(0.32, 0.10 + glow * 0.22))
                    )
                }
                // Use generous transparency-layer bounds so subtle glow is never clipped into a visible box.
                ctx.beginTransparencyLayer(in: bounds, auxiliaryInfo: nil)
                ctx.draw(tile.image, in: drawRect)
                ctx.setBlendMode(.destinationIn)
                let feather = min(drawRect.width * 0.55, fontSize * 0.34)
                let front = drawRect.minX - feather + (drawRect.width + 2 * feather) * reveal
                ctx.drawLinearGradient(
                    Self.wipeGradient,
                    start: CGPoint(x: front - feather, y: 0),
                    end: CGPoint(x: front + feather, y: 0),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
                ctx.endTransparencyLayer()
                ctx.restoreGState()
            }
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    private struct PieceSpec {
        let text: String
        let start: TimeInterval
        let end: TimeInterval
        let emphasisStart: TimeInterval
        let emphasisEnd: TimeInterval
        let isLongTone: Bool
    }

    private func buildTiles(for line: LyricLine, in bounds: CGRect, scale: CGFloat) -> [GlyphTile] {
        let pieces: [PieceSpec]
        if !line.words.isEmpty {
            var expanded: [PieceSpec] = []
            for word in line.words {
                let text = Self.displayText(word.text)
                let start = word.startTime
                let dur = max(word.duration, 0.06)
                let end = start + dur
                let chars = Array(text)
                let isLong = dur >= 0.65
                // Stagger per-character long-tone emphasis for multi-character sustained syllables
                // so glyphs swell in a continuous wave rather than popping as one rigid block.
                if isLong && chars.count >= 2 && chars.count <= 16 {
                    let count = Double(chars.count)
                    let revealStep = dur / count
                    let totalStagger = min(dur * 0.42, Double(chars.count - 1) * 0.095)
                    let staggerStep = totalStagger / max(count - 1, 1)
                    for (idx, ch) in chars.enumerated() {
                        let cStart = start + Double(idx) * revealStep
                        let cEnd = min(end, cStart + revealStep * 1.15)
                        let eStart = start + Double(idx) * staggerStep
                        let eEnd = end + Double(idx) * staggerStep * 0.35
                        expanded.append(PieceSpec(
                            text: String(ch),
                            start: cStart,
                            end: max(cEnd, cStart + 0.05),
                            emphasisStart: eStart,
                            emphasisEnd: max(eEnd, eStart + 0.55),
                            isLongTone: true
                        ))
                    }
                } else {
                    expanded.append(PieceSpec(
                        text: text,
                        start: start,
                        end: end,
                        emphasisStart: start,
                        emphasisEnd: end,
                        isLongTone: isLong
                    ))
                }
            }
            pieces = expanded
        } else {
            let chars = Array(Self.displayText(line.text))
            guard !chars.isEmpty else { return [] }
            // Estimate realistic vocal duration so instrumental gaps do not stretch the last syllable into a fake long-tone glow.
            let rawSpan = max(nextLineTime - line.time, 0.4)
            let vocalCap = max(0.8, Double(chars.count) * 0.38 + 0.65)
            let totalDuration = min(rawSpan, vocalCap)
            let step = totalDuration / Double(chars.count)
            pieces = chars.enumerated().map { idx, ch in
                let start = line.time + Double(idx) * step
                let end = start + max(step * 1.35, 0.08)
                return PieceSpec(
                    text: String(ch),
                    start: start,
                    end: end,
                    emphasisStart: start,
                    emphasisEnd: end,
                    isLongTone: (end - start) >= 0.65
                )
            }
        }

        let fullString = pieces.map(\.text).joined()
        let attributed = Self.makeAttributedString(fullString, fontSize: fontSize)

        let width = bounds.width
        let height = bounds.height
        let pixelW = Int(ceil(width * scale))
        let pixelH = Int(ceil(height * scale))
        guard pixelW > 0, pixelH > 0, pixelW < 8192, pixelH < 16384,
              let bitmap = CGContext(
                data: nil,
                width: pixelW,
                height: pixelH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return [] }

        bitmap.scaleBy(x: scale, y: scale)
        bitmap.textMatrix = .identity
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let framePath = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: height), transform: nil)
        let ctFrame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), framePath, nil)
        CTFrameDraw(ctFrame, bitmap)
        guard let fullImage = bitmap.makeImage() else { return [] }

        let ctLines = CTFrameGetLines(ctFrame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: ctLines.count)
        CTFrameGetLineOrigins(ctFrame, CFRangeMake(0, 0), &origins)

        var pieceRanges: [(range: NSRange, spec: PieceSpec)] = []
        var utf16Offset = 0
        for p in pieces {
            let len = (p.text as NSString).length
            pieceRanges.append((NSRange(location: utf16Offset, length: len), p))
            utf16Offset += len
        }

        var result: [GlyphTile] = []
        var lineTop = height
        for (idx, ctLine) in ctLines.enumerated() {
            let origin = origins[idx]
            var descent: CGFloat = 0
            CTLineGetTypographicBounds(ctLine, nil, &descent, nil)
            let lineBottom = idx == ctLines.count - 1 ? 0 : max(0, origin.y - descent - 1)
            let cfRange = CTLineGetStringRange(ctLine)
            let nsLineRange = NSRange(location: cfRange.location, length: cfRange.length)

            for entry in pieceRanges {
                let inter = NSIntersectionRange(entry.range, nsLineRange)
                guard inter.length > 0 else { continue }
                let sub = (fullString as NSString).substring(with: inter)
                if sub.allSatisfy(\.isWhitespace) { continue }

                let x0 = CTLineGetOffsetForStringIndex(ctLine, inter.location, nil) + origin.x
                let x1 = CTLineGetOffsetForStringIndex(ctLine, NSMaxRange(inter), nil) + origin.x
                let leftPx = max(0, floor(min(x0, x1) * scale))
                let rightPx = min(CGFloat(fullImage.width), ceil(max(x0, x1) * scale))
                let crop = CGRect(
                    x: leftPx,
                    y: floor((height - lineTop) * scale),
                    width: rightPx - leftPx,
                    height: ceil((lineTop - lineBottom) * scale)
                )
                guard crop.width > 0, crop.height > 0, let cropped = fullImage.cropping(to: crop) else { continue }
                let tileRect = CGRect(
                    x: crop.minX / scale,
                    y: height - crop.maxY / scale,
                    width: crop.width / scale,
                    height: crop.height / scale
                )
                result.append(GlyphTile(
                    image: cropped,
                    rect: tileRect,
                    startTime: entry.spec.start,
                    endTime: entry.spec.end,
                    emphasisStartTime: entry.spec.emphasisStart,
                    emphasisEndTime: entry.spec.emphasisEnd,
                    isLongTone: entry.spec.isLongTone
                ))
            }
            lineTop = lineBottom
        }
        return result
    }

    static func measureSize(line: LyricLine, fontSize: CGFloat, width: CGFloat?) -> CGSize {
        let text = line.words.isEmpty
            ? displayText(line.text)
            : line.words.map { displayText($0.text) }.joined()
        let attributed = makeAttributedString(text, fontSize: fontSize)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let maxW = width ?? CGFloat.greatestFiniteMagnitude
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRangeMake(0, 0),
            nil,
            CGSize(width: maxW, height: .greatestFiniteMagnitude),
            nil
        )
        return CGSize(width: width ?? ceil(suggested.width), height: ceil(suggested.height) + 2)
    }

    /// Shared typographic metrics matching SwiftUI `AppleMusicLyricRow` 1:1 so activating/deactivating
    /// a word-timed lyric line produces zero kerning, baseline, or line-wrap jump.
    nonisolated static let lyricTracking: CGFloat = -0.45
    nonisolated static let lyricLineSpacing: CGFloat = 5.0

    private static func makeAttributedString(_ text: String, fontSize: CGFloat) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lyricLineSpacing
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byWordWrapping
        let font = UIFont.systemFont(ofSize: fontSize, weight: .bold)
        return NSAttributedString(string: text, attributes: [
            .font: font,
            .kern: lyricTracking,
            .foregroundColor: UIColor.white,
            .paragraphStyle: paragraph
        ])
    }

    private static func displayText(_ text: String) -> String {
        let isJapaneseOrKorean = text.unicodeScalars.contains { scalar in
            (0x3040...0x30FF).contains(scalar.value) || (0xAC00...0xD7AF).contains(scalar.value)
        }
        return isJapaneseOrKorean ? text : TextDisplayConverter.display(text)
    }
}
