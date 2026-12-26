import AVFoundation
import SwiftUI
import UIKit

// MARK: - Apple Music Motion Cover Service & Seamless Video Overlay

actor MotionCoverService {
    static let shared = MotionCoverService()

    private var cache: [String: URL?] = [:]
    private var inFlight: [String: Task<URL?, Never>] = [:]

    /// Extracts an Apple Music animated artwork video URL (`.m3u8` or `.mp4`) from Apple Music album HTML.
    nonisolated static func extractMotionVideoURL(from html: String) -> URL? {
        let patterns = [
            #"https://mvod\.itunes\.apple\.com/[^"'\s<>]+\.(?:m3u8|mp4)[^"'\s<>]*"#,
            #"https://[a-z0-9\-]+\.mzstatic\.com/[^"'\s<>]+(?:motion|editorialVideo|amp)[^"'\s<>]*\.(?:m3u8|mp4)[^"'\s<>]*"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(html.startIndex..<html.endIndex, in: html)
            if let match = regex.firstMatch(in: html, options: [], range: range),
               let swiftRange = Range(match.range, in: html) {
                let raw = String(html[swiftRange])
                    .replacingOccurrences(of: "\\u002F", with: "/")
                    .replacingOccurrences(of: "&amp;", with: "&")
                if let url = URL(string: raw) {
                    return url
                }
            }
        }
        return nil
    }

    func resolveMotionCoverURL(title: String, artist: String, album: String) async -> URL? {
        let cleanTitle = ArtistNormalizer.cleanTitleForSearch(title)
        let cleanArtist = ArtistNormalizer.primaryArtist(from: artist)
        let cacheKey = "\(cleanTitle.lowercased())|\(cleanArtist.lowercased())|\(album.lowercased())"
        if let cached = cache[cacheKey] {
            return cached
        }
        if let running = inFlight[cacheKey] {
            return await running.value
        }

        let task = Task<URL?, Never> {
            guard NetworkRegionDetector.canUseOverseas else { return nil }
            let term = [cleanTitle, cleanArtist].filter { !$0.isEmpty }.joined(separator: " ")
            guard !term.isEmpty,
                  let encoded = term.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
                  let searchURL = URL(string: "https://itunes.apple.com/search?term=\(encoded)&entity=song&limit=3") else {
                return nil
            }
            var searchReq = AudioService.request(url: searchURL, timeout: 4.0)
            searchReq.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, _) = try? await URLSession.shared.data(for: searchReq),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = json["results"] as? [[String: Any]],
                  let first = results.first,
                  let collectionURLStr = first["collectionViewUrl"] as? String,
                  let albumPageURL = URL(string: collectionURLStr) else {
                return nil
            }
            var pageReq = AudioService.request(url: albumPageURL, timeout: 4.5)
            pageReq.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
            guard let (pageData, _) = try? await URLSession.shared.data(for: pageReq),
                  let html = String(data: pageData, encoding: .utf8) else {
                return nil
            }
            return Self.extractMotionVideoURL(from: html)
        }

        inFlight[cacheKey] = task
        let resolved = await task.value
        inFlight[cacheKey] = nil
        if cache.count >= 64 { cache.removeAll() }
        cache[cacheKey] = resolved
        return resolved
    }
}

/// Muted looping `AVQueuePlayer` + `AVPlayerLooper` overlay that fades smoothly over static album art.
struct MotionCoverOverlayView: View {
    let trackID: String
    let title: String
    let artist: String
    let album: String
    let isPlaying: Bool
    var cornerRadius: CGFloat = 16

    @State private var videoURL: URL?
    @State private var isReadyToDisplay: Bool = false

    var body: some View {
        Group {
            if let videoURL {
                LoopingCoverPlayerRepresentable(
                    url: videoURL,
                    isPlaying: isPlaying,
                    onReady: {
                        withAnimation(.easeInOut(duration: 0.45)) {
                            isReadyToDisplay = true
                        }
                    }
                )
                .opacity(isReadyToDisplay ? 1 : 0)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .allowsHitTesting(false)
            }
        }
        .task(id: trackID) {
            isReadyToDisplay = false
            videoURL = nil
            guard !trackID.isEmpty, !title.isEmpty else { return }
            let resolved = await MotionCoverService.shared.resolveMotionCoverURL(
                title: title,
                artist: artist,
                album: album
            )
            guard !Task.isCancelled else { return }
            videoURL = resolved
        }
    }
}

private struct LoopingCoverPlayerRepresentable: UIViewRepresentable {
    let url: URL
    let isPlaying: Bool
    let onReady: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        context.coordinator.configure(view: view, url: url, isPlaying: isPlaying, onReady: onReady)
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        context.coordinator.update(view: uiView, url: url, isPlaying: isPlaying, onReady: onReady)
    }

    static func dismantleUIView(_ uiView: PlayerContainerView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    final class PlayerContainerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    final class Coordinator {
        private var currentURL: URL?
        private var player: AVQueuePlayer?
        private var looper: AVPlayerLooper?
        private var statusObs: NSKeyValueObservation?

        func configure(view: PlayerContainerView, url: URL, isPlaying: Bool, onReady: @escaping () -> Void) {
            currentURL = url
            let item = AVPlayerItem(url: url)
            item.preferredForwardBufferDuration = 4.0
            let queuePlayer = AVQueuePlayer()
            queuePlayer.isMuted = true
            queuePlayer.actionAtItemEnd = .none
            queuePlayer.automaticallyWaitsToMinimizeStalling = false
            let playerLooper = AVPlayerLooper(player: queuePlayer, templateItem: item)

            view.playerLayer.player = queuePlayer
            view.playerLayer.videoGravity = .resizeAspectFill
            view.backgroundColor = .clear

            statusObs = item.observe(\.status, options: [.new]) { observed, _ in
                if observed.status == .readyToPlay {
                    DispatchQueue.main.async { onReady() }
                }
            }

            self.player = queuePlayer
            self.looper = playerLooper
            if isPlaying {
                queuePlayer.play()
            }
        }

        func update(view: PlayerContainerView, url: URL, isPlaying: Bool, onReady: @escaping () -> Void) {
            if currentURL != url {
                teardown()
                configure(view: view, url: url, isPlaying: isPlaying, onReady: onReady)
                return
            }
            if isPlaying {
                player?.play()
            } else {
                player?.pause()
            }
        }

        func teardown() {
            statusObs?.invalidate()
            statusObs = nil
            player?.pause()
            looper?.disableLooping()
            looper = nil
            player = nil
            currentURL = nil
        }
    }
}
