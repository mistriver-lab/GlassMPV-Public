import AVFoundation
import Foundation
import MediaPlayer
import UIKit

public struct ReaderBookmark: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let bookKey: String
    public let chapterIndex: Int
    public let chapterItemId: String
    public let chapterTitle: String
    public let charOffset: Int
    public let excerpt: String
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        bookKey: String,
        chapterIndex: Int,
        chapterItemId: String,
        chapterTitle: String,
        charOffset: Int,
        excerpt: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.bookKey = bookKey
        self.chapterIndex = chapterIndex
        self.chapterItemId = chapterItemId
        self.chapterTitle = chapterTitle
        self.charOffset = charOffset
        self.excerpt = excerpt
        self.createdAt = createdAt
    }
}

@MainActor
public final class ReaderBookmarkStore: ObservableObject {
    public static let shared = ReaderBookmarkStore()

    @Published public private(set) var bookmarks: [ReaderBookmark] = []
    private let storageKey: String

    public init(storageKey: String = "glassread.reader.bookmarks.v1") {
        self.storageKey = storageKey
        load()
    }

    public func bookmarks(for book: BookItem) -> [ReaderBookmark] {
        bookmarks
            .filter { $0.bookKey == book.id }
            .sorted { $0.createdAt > $1.createdAt }
    }

    public func matchingBookmark(for book: BookItem, chapterIndex: Int, charOffset: Int) -> ReaderBookmark? {
        bookmarks.first {
            $0.bookKey == book.id
                && $0.chapterIndex == chapterIndex
                && abs($0.charOffset - charOffset) <= 120
        }
    }

    @discardableResult
    public func toggleBookmark(
        book: BookItem,
        chapterIndex: Int,
        chapterItemId: String,
        chapterTitle: String,
        charOffset: Int,
        excerpt: String
    ) -> Bool {
        if let existing = matchingBookmark(for: book, chapterIndex: chapterIndex, charOffset: charOffset) {
            remove(existing)
            return false
        }
        let cleanedExcerpt = excerpt
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = String(cleanedExcerpt.prefix(64))
        let item = ReaderBookmark(
            bookKey: book.id,
            chapterIndex: chapterIndex,
            chapterItemId: chapterItemId,
            chapterTitle: chapterTitle,
            charOffset: max(0, charOffset),
            excerpt: preview.isEmpty ? chapterTitle : preview
        )
        bookmarks.insert(item, at: 0)
        persist()
        return true
    }

    public func remove(_ bookmark: ReaderBookmark) {
        bookmarks.removeAll { $0.id == bookmark.id }
        persist()
    }

    private func load() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([ReaderBookmark].self, from: data) {
            bookmarks = decoded
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(bookmarks) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}

/// Registers AVAudioSession outputVolume KVO outside `@MainActor` so Swift 6 never injects
/// a main-queue isolation assertion if CoreAudio delivers KVO changes on an audio thread.
private func observeAudioSessionOutputVolume(
    _ session: AVAudioSession,
    onChange: @escaping @Sendable (Float) -> Void
) -> NSKeyValueObservation {
    session.observe(\.outputVolume, options: [.new, .old]) { _, change in
        guard let newVal = change.newValue else { return }
        onChange(newVal)
    }
}

/// Hardware volume-button page turner (WeRead / Kindle style).
/// Uses a hidden MPVolumeView + AVAudioSession outputVolume KVO to intercept volume up/down presses
/// and restore the volume slider back to baseline without changing audible media volume.
@MainActor
public final class VolumeButtonPageTurner {
    public var onVolumeUp: (() -> Void)?
    public var onVolumeDown: (() -> Void)?

    private var observation: NSKeyValueObservation?
    private var hiddenVolumeView: MPVolumeView?
    private var baselineVolume: Float = 0.5
    private var isRestoring = false
    private var isRunning = false

    public init() {}

    public func start() {
        guard !isRunning else { return }
        isRunning = true

        let session = AVAudioSession.sharedInstance()
        try? session.setActive(true)
        let current = session.outputVolume
        // Avoid clamping at 0.0 or 1.0 where hardware button presses wouldn't emit a delta.
        baselineVolume = min(0.85, max(0.15, current))

        let volumeView = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 1, height: 1))
        volumeView.alpha = 0.01
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
           let window = scene.windows.first {
            window.addSubview(volumeView)
        }
        hiddenVolumeView = volumeView

        if abs(current - baselineVolume) > 0.02 {
            setSystemVolumeSilently(baselineVolume)
        }

        observation = observeAudioSessionOutputVolume(session) { [weak self] newVal in
            Task { @MainActor [weak self] in
                self?.handleVolumeChanged(newVal)
            }
        }
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        observation?.invalidate()
        observation = nil
        hiddenVolumeView?.removeFromSuperview()
        hiddenVolumeView = nil
    }

    private func handleVolumeChanged(_ newVolume: Float) {
        guard isRunning, !isRestoring else { return }
        let delta = newVolume - baselineVolume
        guard abs(delta) > 0.005 else { return }
        if delta > 0 {
            onVolumeUp?()
        } else {
            onVolumeDown?()
        }
        setSystemVolumeSilently(baselineVolume)
    }

    private func setSystemVolumeSilently(_ value: Float) {
        guard let slider = hiddenVolumeView?.subviews.compactMap({ $0 as? UISlider }).first else { return }
        isRestoring = true
        slider.value = value
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.isRestoring = false
        }
    }
}
