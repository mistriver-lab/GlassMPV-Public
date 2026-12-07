import AVFoundation
import SwiftUI
import UIKit

@MainActor
enum SharedFormatters {
    static let byteCount: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()
}

@MainActor
final class LocalThumbnailCache {
    static let shared = LocalThumbnailCache()
    private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 80
        return c
    }()

    private init() {}

    func image(forPath path: String) -> UIImage? {
        cache.object(forKey: path as NSString)
    }

    func store(_ image: UIImage, forPath path: String) {
        cache.setObject(image, forKey: path as NSString)
    }
}

struct AsyncLocalThumbnailView<Placeholder: View>: View {
    let path: String?
    @ViewBuilder let placeholder: () -> Placeholder
    @State private var loadedImage: UIImage?

    var body: some View {
        Group {
            if let path, let cached = LocalThumbnailCache.shared.image(forPath: path) ?? loadedImage {
                Image(uiImage: cached)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder()
            }
        }
        .task(id: path) {
            guard let path, !path.isEmpty else {
                loadedImage = nil
                return
            }
            if let cached = LocalThumbnailCache.shared.image(forPath: path) {
                loadedImage = cached
                return
            }
            loadedImage = nil
            let decoded: UIImage? = await Task.detached(priority: .utility) {
                UIImage(contentsOfFile: path)
            }.value
            if !Task.isCancelled, let decoded {
                LocalThumbnailCache.shared.store(decoded, forPath: path)
                loadedImage = decoded
            }
        }
    }
}

struct CachedBitmapSubtitleImageView: View {
    let bitmap: FFmpegSubtitleBitmapFrame?
    let canvasSize: CGSize
    @State private var cachedImage: UIImage?
    @State private var cachedKey: String

    init(bitmap: FFmpegSubtitleBitmapFrame?, canvasSize: CGSize) {
        self.bitmap = bitmap
        self.canvasSize = canvasSize
        self._cachedKey = State(initialValue: Self.makeFrameKey(for: bitmap))
        self._cachedImage = State(initialValue: bitmap?.makeUIImage())
    }

    private static func makeFrameKey(for bitmap: FFmpegSubtitleBitmapFrame?) -> String {
        guard let bitmap else { return "none" }
        return "\(bitmap.startTime)-\(bitmap.expiresAt)-\(bitmap.width)x\(bitmap.height)-\(bitmap.x),\(bitmap.y)-\(bitmap.rgbaData.count)"
    }

    private var frameKey: String {
        Self.makeFrameKey(for: bitmap)
    }

    var body: some View {
        let cw = max(1, CGFloat(bitmap?.canvasWidth ?? 1920))
        let ch = max(1, CGFloat(bitmap?.canvasHeight ?? 1080))
        ZStack(alignment: .topLeading) {
            Color.clear
            if let bitmap, let cachedImage {
                Image(uiImage: cachedImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(
                        width: canvasSize.width * CGFloat(bitmap.width) / cw,
                        height: canvasSize.height * CGFloat(bitmap.height) / ch
                    )
                    .position(
                        x: canvasSize.width * (CGFloat(bitmap.x) + CGFloat(bitmap.width) * 0.5) / cw,
                        y: canvasSize.height * (CGFloat(bitmap.y) + CGFloat(bitmap.height) * 0.5) / ch
                    )
            }
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .onAppear { syncImageIfNeeded() }
        .onChange(of: frameKey) { _, _ in syncImageIfNeeded() }
    }

    private func syncImageIfNeeded() {
        let key = frameKey
        guard key != cachedKey || (bitmap != nil && cachedImage == nil) else { return }
        cachedKey = key
        cachedImage = bitmap?.makeUIImage()
    }
}

@MainActor
final class AudioSessionPlaybackObserver {
    nonisolated(unsafe) private var tokens: [NSObjectProtocol] = []
    private var wasPlayingBeforeInterruption = false

    func start(
        isPlaying: @escaping @MainActor () -> Bool,
        onPauseForRouteDisconnect: @escaping @MainActor () -> Void,
        onPauseForInterruption: @escaping @MainActor () -> Void,
        onResumeAfterInterruption: @escaping @MainActor () -> Void,
        onMediaServicesReset: (@MainActor () -> Void)? = nil
    ) {
        stop()
        let nc = NotificationCenter.default
        tokens.append(nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { notification in
            let reasonRaw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor in
                guard let reasonRaw,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw),
                      reason == .oldDeviceUnavailable,
                      isPlaying() else { return }
                onPauseForRouteDisconnect()
            }
        })
        tokens.append(nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor [weak self] in
                guard let self, let typeRaw,
                      let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
                switch type {
                case .began:
                    self.wasPlayingBeforeInterruption = isPlaying()
                    if self.wasPlayingBeforeInterruption {
                        onPauseForInterruption()
                    }
                case .ended:
                    let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
                    let shouldResume = self.wasPlayingBeforeInterruption && options.contains(.shouldResume)
                    self.wasPlayingBeforeInterruption = false
                    if shouldResume {
                        onResumeAfterInterruption()
                    }
                @unknown default:
                    break
                }
            }
        })
        tokens.append(nc.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                try? AVAudioSession.sharedInstance().setActive(true)
                onMediaServicesReset?()
            }
        })
    }

    func stop() {
        let nc = NotificationCenter.default
        tokens.forEach { nc.removeObserver($0) }
        tokens.removeAll()
    }

    deinit {
        let nc = NotificationCenter.default
        tokens.forEach { nc.removeObserver($0) }
    }
}
