import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import MediaPlayer
import UIKit

// MARK: - iOS 26 Lock Screen 3:4 Animated Poster Artwork Engine
//
// Synthesizes a lightweight, seamless 4-second 3:4 looping MP4 poster (540x720 @ 30fps)
// from any album cover with a gentle Ken Burns breathing motion and ambient backdrop,
// cached on disk under Caches/LockScreenPosters/ and fed to MPNowPlayingInfoProperty3x4AnimatedArtwork.

actor LockScreenArtworkEngine {
    static let shared = LockScreenArtworkEngine()

    struct PosterAssets: Sendable {
        let artworkID: String
        let previewImageURL: URL
        let videoFileURL: URL
    }

    private let width = 720
    private let height = 960
    private let fps: Int32 = 30
    private let durationSeconds: Int = 4
    private var inFlight: [String: Task<PosterAssets?, Never>] = [:]

    private var cacheDirectory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("LockScreenPostersV2", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Downloads and center-crops a real motion cover video (Apple Music / NetEase) into a 3:4 H.264
    /// poster suitable for iOS 26 Lock Screen `MPNowPlayingInfoProperty3x4AnimatedArtwork`, falling back
    /// cleanly to static Ken Burns synthesis when unavailable or not a direct MP4.
    func preparePosterFromMotionVideo(
        trackID: String,
        motionVideoURL: URL,
        fallbackImage: UIImage
    ) async -> PosterAssets? {
        let key = sanitizeID(trackID) + "_motion"
        let videoURL = cacheDirectory.appendingPathComponent("\(key)_3x4.mp4")
        let previewURL = cacheDirectory.appendingPathComponent("\(key)_3x4.jpg")

        if FileManager.default.fileExists(atPath: videoURL.path),
           FileManager.default.fileExists(atPath: previewURL.path) {
            return PosterAssets(artworkID: "poster-\(key)", previewImageURL: previewURL, videoFileURL: videoURL)
        }

        // Only direct progressive MP4s can be downloaded and center-cropped reliably without HLS remuxing.
        let pathExt = motionVideoURL.pathExtension.lowercased()
        if pathExt == "mp4" || motionVideoURL.absoluteString.lowercased().contains(".mp4") {
            let tmpDownload = cacheDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
            defer { try? FileManager.default.removeItem(at: tmpDownload) }
            do {
                var req = URLRequest(url: motionVideoURL)
                req.timeoutInterval = 12
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode), data.count > 16_384 {
                    try data.write(to: tmpDownload, options: .atomic)
                    if await Self.cropVideoTo3x4(sourceURL: tmpDownload, outputURL: videoURL, previewURL: previewURL, fallbackImage: fallbackImage) {
                        return PosterAssets(artworkID: "poster-\(key)", previewImageURL: previewURL, videoFileURL: videoURL)
                    }
                }
            } catch {
                // Fall back to high-res Ken Burns poster below.
            }
        }
        return await preparePoster(trackID: trackID, sourceImage: fallbackImage)
    }

    nonisolated private static func cropVideoTo3x4(
        sourceURL: URL,
        outputURL: URL,
        previewURL: URL,
        fallbackImage: UIImage
    ) async -> Bool {
        let asset = AVURLAsset(url: sourceURL)
        guard let videoTrack = try? await asset.loadTracks(withMediaType: .video).first else {
            return false
        }
        let naturalSize = (try? await videoTrack.load(.naturalSize)) ?? .zero
        let transform = (try? await videoTrack.load(.preferredTransform)) ?? .identity
        let duration = (try? await asset.load(.duration)) ?? .zero
        guard naturalSize.width > 16, naturalSize.height > 16, duration.seconds >= 0.8 else {
            return false
        }
        let transformed = naturalSize.applying(transform)
        let srcW = abs(transformed.width)
        let srcH = abs(transformed.height)
        guard srcW > 16, srcH > 16 else { return false }

        // Save first-frame preview image (fallback to cover image if generator fails).
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let previewImage: UIImage
        if let cg = try? await generator.image(at: .zero).image {
            previewImage = UIImage(cgImage: cg)
        } else {
            previewImage = fallbackImage
        }
        guard let jpg = previewImage.jpegData(compressionQuality: 0.88) else { return false }
        try? jpg.write(to: previewURL, options: .atomic)

        // If already ~3:4 aspect ratio (within 6%), reuse original MP4 directly without re-encoding.
        let ratio = srcW / srcH
        if abs(ratio - 0.75) < 0.045 {
            if FileManager.default.fileExists(atPath: outputURL.path) {
                try? FileManager.default.removeItem(at: outputURL)
            }
            if (try? FileManager.default.copyItem(at: sourceURL, to: outputURL)) != nil {
                return true
            }
        }

        // Center-crop video-only track to 3:4 using AVMutableComposition + AVMutableVideoComposition.
        let composition = AVMutableComposition()
        guard let compTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            return false
        }
        let clippedDuration = CMTime(seconds: min(duration.seconds, 8.0), preferredTimescale: 600)
        do {
            try compTrack.insertTimeRange(CMTimeRange(start: .zero, duration: clippedDuration), of: videoTrack, at: .zero)
        } catch {
            return false
        }

        let targetW: CGFloat = 720
        let targetH: CGFloat = 960
        let scale = max(targetW / srcW, targetH / srcH)
        let scaledW = srcW * scale
        let scaledH = srcH * scale
        let tx = (targetW - scaledW) * 0.5
        let ty = (targetH - scaledH) * 0.5

        let finalTransform = transform
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: tx, y: ty))

        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compTrack)
        layerInstruction.setTransform(finalTransform, at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: clippedDuration)
        instruction.layerInstructions = [layerInstruction]

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = CGSize(width: targetW, height: targetH)
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        videoComposition.instructions = [instruction]

        let tmpOut = outputURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: tmpOut) }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            return false
        }
        exporter.outputURL = tmpOut
        exporter.outputFileType = .mp4
        exporter.videoComposition = videoComposition
        exporter.shouldOptimizeForNetworkUse = true
        await exporter.export()
        guard exporter.status == .completed else { return false }
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }
        return (try? FileManager.default.moveItem(at: tmpOut, to: outputURL)) != nil
    }

    func preparePoster(trackID: String, sourceImage: UIImage) async -> PosterAssets? {
        let key = sanitizeID(trackID)
        let videoURL = cacheDirectory.appendingPathComponent("\(key)_3x4.mp4")
        let previewURL = cacheDirectory.appendingPathComponent("\(key)_3x4.jpg")

        if FileManager.default.fileExists(atPath: videoURL.path),
           FileManager.default.fileExists(atPath: previewURL.path) {
            return PosterAssets(artworkID: "poster-\(key)", previewImageURL: previewURL, videoFileURL: videoURL)
        }

        if let existing = inFlight[key] {
            return await existing.value
        }

        guard let cgImage = sourceImage.cgImage else { return nil }
        let targetWidth = width
        let targetHeight = height
        let targetFPS = fps
        let totalFrames = Int(fps) * durationSeconds

        let task = Task.detached(priority: .utility) { () -> PosterAssets? in
            do {
                try await Self.renderLoopingPoster(
                    source: cgImage,
                    width: targetWidth,
                    height: targetHeight,
                    fps: targetFPS,
                    totalFrames: totalFrames,
                    previewURL: previewURL,
                    videoURL: videoURL
                )
                return PosterAssets(artworkID: "poster-\(key)", previewImageURL: previewURL, videoFileURL: videoURL)
            } catch {
                try? FileManager.default.removeItem(at: videoURL)
                return nil
            }
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        return result
    }

    /// Builds an iOS 26 MPMediaItemAnimatedArtwork using nonisolated @Sendable handlers.
    /// Deliberately does NOT pre-filter via `supportedAnimatedArtworkKeys`, matching Coda/Lyra beta40+
    /// where iOS 26 devices can transiently omit the 3:4 key before NowPlaying activates.
    nonisolated static func makeAnimatedArtwork(from assets: PosterAssets) -> Any? {
        guard FileManager.default.fileExists(atPath: assets.videoFileURL.path) else {
            return nil
        }
        let previewURL = assets.previewImageURL
        let videoURL = assets.videoFileURL
        return MPMediaItemAnimatedArtwork(
            artworkID: assets.artworkID,
            previewImageRequestHandler: { _ in
                guard let data = try? Data(contentsOf: previewURL) else { return nil }
                return UIImage(data: data)
            },
            videoAssetFileURLRequestHandler: { _ in
                FileManager.default.fileExists(atPath: videoURL.path) ? videoURL : nil
            }
        )
    }

    private func sanitizeID(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let str = String(cleaned)
        return str.isEmpty ? "track" : String(str.prefix(48))
    }

    nonisolated private static func renderLoopingPoster(
        source: CGImage,
        width: Int,
        height: Int,
        fps: Int32,
        totalFrames: Int,
        previewURL: URL,
        videoURL: URL
    ) async throws {
        let tmpURL = videoURL.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let writer = try AVAssetWriter(outputURL: tmpURL, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 2_200_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264MainAutoLevel,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false

        let pixelAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: pixelAttrs
        )
        guard writer.canAdd(input) else {
            throw NSError(domain: "LockScreenArtworkEngine", code: 1)
        }
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        var savedPreview = false

        let encodeDeadline = Date().addingTimeInterval(20)
        for frameIndex in 0..<totalFrames {
            while !input.isReadyForMoreMediaData {
                if Task.isCancelled || writer.status != .writing || Date() > encodeDeadline {
                    writer.cancelWriting()
                    throw writer.error ?? NSError(
                        domain: "LockScreenArtworkEngine",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: "Poster encoding aborted or timed out"]
                    )
                }
                try await Task.sleep(nanoseconds: 2_000_000)
            }
            guard writer.status == .writing, let pool = adaptor.pixelBufferPool else { break }
            var pixelBuffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess,
                  let pb = pixelBuffer else { continue }

            CVPixelBufferLockBaseAddress(pb, [])
            if let base = CVPixelBufferGetBaseAddress(pb),
               let ctx = CGContext(
                   data: base,
                   width: width,
                   height: height,
                   bitsPerComponent: 8,
                   bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                   space: colorSpace,
                   bitmapInfo: bitmapInfo
               ) {
                let phase = Double(frameIndex) / Double(totalFrames) * Double.pi * 2.0
                drawPosterFrame(ctx: ctx, source: source, width: CGFloat(width), height: CGFloat(height), phase: phase)
                if !savedPreview, let firstFrame = ctx.makeImage() {
                    let previewImg = UIImage(cgImage: firstFrame)
                    if let jpg = previewImg.jpegData(compressionQuality: 0.86) {
                        try? jpg.write(to: previewURL, options: .atomic)
                        savedPreview = true
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(pb, [])

            let pts = CMTime(value: CMTimeValue(frameIndex), timescale: fps)
            adaptor.append(pb, withPresentationTime: pts)
        }

        input.markAsFinished()
        await writer.finishWriting()

        guard writer.status == .completed else {
            throw writer.error ?? NSError(domain: "LockScreenArtworkEngine", code: 2)
        }
        if FileManager.default.fileExists(atPath: videoURL.path) {
            try FileManager.default.removeItem(at: videoURL)
        }
        try FileManager.default.moveItem(at: tmpURL, to: videoURL)
    }

    nonisolated private static func drawPosterFrame(
        ctx: CGContext,
        source: CGImage,
        width: CGFloat,
        height: CGFloat,
        phase: Double
    ) {
        // Seamless looping Ken Burns breathing wave: sin/cos starts and ends at identical position.
        let breathe = 1.0 + 0.055 * (0.5 - 0.5 * cos(phase))
        let driftX = CGFloat(sin(phase) * 10.0)
        let driftY = CGFloat(cos(phase) * 8.0)

        let srcW = CGFloat(source.width)
        let srcH = CGFloat(source.height)
        let fillScale = max(width / max(srcW, 1), height / max(srcH, 1)) * 1.12 * breathe
        let drawW = srcW * fillScale
        let drawH = srcH * fillScale
        let rect = CGRect(
            x: (width - drawW) * 0.5 + driftX,
            y: (height - drawH) * 0.5 + driftY,
            width: drawW,
            height: drawH
        )

        ctx.interpolationQuality = .high
        ctx.draw(source, in: rect)

        // Subtle top/bottom vignette so iOS Lock Screen clock and Liquid Glass transport controls stay legible.
        let colors = [
            UIColor.black.withAlphaComponent(0.32).cgColor,
            UIColor.clear.cgColor,
            UIColor.clear.cgColor,
            UIColor.black.withAlphaComponent(0.46).cgColor,
        ] as CFArray
        let locations: [CGFloat] = [0.0, 0.24, 0.68, 1.0]
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: height),
                end: CGPoint(x: 0, y: 0),
                options: []
            )
        }
    }
}
