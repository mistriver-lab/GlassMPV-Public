import AVFoundation
import Foundation
import MediaPlayer
import SwiftUI
import UIKit

// MARK: - Playback engine (AVPlayer + queue + Now Playing)
//
// Progress is polled by the views with TimelineView (0.25s) — no
// periodic time observer token to manage, so this class needs no deinit.

@MainActor
final class AudioPlayerManager: ObservableObject {
    enum RepeatMode: String, CaseIterable {
        case off, all, one
        var label: String {
            switch self {
            case .off: return "关闭"
            case .all: return "全部"
            case .one: return "单曲"
            }
        }
    }

    @Published private(set) var currentTrack: Track? {
        didSet {
            if currentTrack?.id != oldValue?.id {
                handleTrackISRCUpdate(for: currentTrack)
            }
        }
    }
    private var resolvedISRCByTrackID: [String: String] = [:]
    private var isrcLookupTask: Task<Void, Never>?
    @Published private(set) var queue: [Track] = []
    @Published private(set) var currentIndex: Int = 0
    @Published private(set) var isPlaying = false {
        didSet {
            if isPlaying != oldValue {
                MusicHapticsEngine.shared.setPlaying(isPlaying)
            }
        }
    }
    @Published private(set) var isResolving = false
    @Published private(set) var resolveError: String?
    @Published private(set) var resolvedSource: AudioService.ResolvedSource?
    @Published private(set) var resolvedProviderDetail: String?
    @Published private(set) var currentSourceCandidateID: String?
    @Published private(set) var currentSourceTitle: String?
    @Published private(set) var currentSourceArtist: String?
    /// 最近一次解析到的可播放地址（下载用；本地文件时就是本地地址）。
    @Published private(set) var lastResolvedURL: URL?
    @Published private(set) var lastResolvedHeaders: [String: String] = [:]
    /// 睡眠定时结束时间（nil = 未开启），界面用 TimelineView 轮询算剩余时间。
    @Published private(set) var sleepEndsAt: Date?
    /// 开始播放一首歌时回调（ContentView 接去记「最近播放」）。
    var onTrackStarted: ((Track) -> Void)?
    /// 自动切歌时是否跳过该曲（ContentView 接黑名单）。
    var isTrackBlocked: ((Track) -> Bool)?
    /// 供 Spotify 智能加权随机读取用户红心与最近播放冷却信息。
    var likedTrackIDsProvider: (() -> Set<String>)?
    var recentTrackIDsProvider: (() -> [String])?

    /// 下一首提前解析 + AVPlayerItem 预缓冲缓存（切歌零等待秒播）。
    private struct PrewarmedTrack {
        let trackID: String
        let resolved: ResolvedAudio
        let item: AVPlayerItem
        let loader: (any AudioStreamAssetLoader)?
        let createdAt: Date
    }
    private var prewarmedNext: PrewarmedTrack?
    private var prewarmTask: Task<PrewarmedTrack?, Never>?
    private var prewarmTargetTrackID: String?

    /// 从 AVAsset 读到的真实时长（流式 MP3 的 item.duration 一开始常为不定值）。
    @Published private(set) var assetDuration: TimeInterval = 0
    @Published private(set) var lyricLines: [LyricLine] = []
    @Published private(set) var lyricsSynced = false
    @Published private(set) var lyricsSourceName: String = ""
    @Published private(set) var lyricsHasTranslation = false
    @Published private(set) var lyricsSyncReport: LyricSyncReport = .ok
    private var lyricsSourceDuration: TimeInterval?
    private var hasManuallySelectedLyrics = false
    private var hasAutoRematchedLyricsForCurrentTrack = false
    @Published var shuffleEnabled = false {
        didSet {
            if shuffleEnabled {
                rebuildShuffleOrder(anchoring: currentIndex)
            } else {
                shuffleOrder = []
                shuffleCursor = 0
            }
        }
    }
    @Published var shuffleAlgorithm: ShuffleAlgorithm = {
        if let raw = UserDefaults.standard.string(forKey: ShuffleAlgorithm.storageKey),
           let saved = ShuffleAlgorithm(rawValue: raw) {
            return saved
        }
        return .spotifyBalanced
    }() {
        didSet {
            UserDefaults.standard.set(shuffleAlgorithm.rawValue, forKey: ShuffleAlgorithm.storageKey)
            if shuffleEnabled {
                rebuildShuffleOrder(anchoring: currentIndex)
            }
        }
    }
    @Published private(set) var shuffleOrder: [Int] = []
    @Published private(set) var shuffleCursor: Int = 0
    @Published var repeatMode: RepeatMode = .off
    /// Apple Music style Infinite Autoplay (∞): automatically appends similar recommended tracks when queue runs low.
    @Published var autoPlayEnabled: Bool = {
        if UserDefaults.standard.object(forKey: "GlassMusic.autoPlayEnabled") == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: "GlassMusic.autoPlayEnabled")
    }() {
        didSet {
            UserDefaults.standard.set(autoPlayEnabled, forKey: "GlassMusic.autoPlayEnabled")
            if autoPlayEnabled, let seed = currentTrack {
                Task { [weak self] in
                    _ = await self?.extendQueueIfNeeded(seed: seed)
                }
            } else if !autoPlayEnabled {
                discardAutoPlayTracks()
            }
        }
    }
    @Published private(set) var isExtendingQueue: Bool = false
    /// Track IDs appended by Infinite Autoplay so the Playing Next UI can clearly separate them.
    @Published private(set) var autoPlayAddedIDs: Set<String> = []
    /// Optional override hook for tests; defaults to `AutoRecommendEngine.fetchRelatedTracks`.
    var relatedTracksProvider: (@Sendable (Track, Set<String>, Set<String>) async -> [Track])?

    /// Lyrics sync offset in seconds, adjustable in +/-0.5s steps from the UI.
    @AppStorage("GlassMusic.lyricsOffset") var lyricsOffset: Double = 0
    /// Smooth track-transition fade duration in seconds (0 = default crisp 0.18s anti-pop ramp).
    @AppStorage("GlassMusic.crossfadeDuration") var crossfadeDuration: Double = 0
    /// Automatically switch to the next fallback source (preserving position) on repeated/sustained mid-stream stalls.
    @AppStorage("GlassMusic.autoStallFallback") var autoStallFallbackEnabled: Bool = true

    private let player = AVPlayer()
    /// Binds `AVPlayer` directly to MediaRemote so iOS `MAMusicHapticsManager` / `hapticd`
    /// can synchronize Apple's official Music Haptics timeline with this player instance.
    private lazy var nowPlayingSession: MPNowPlayingSession = {
        let session = MPNowPlayingSession(players: [player])
        session.automaticallyPublishesNowPlayingInfo = false
        return session
    }()
    private nonisolated(unsafe) var finishObserver: NSObjectProtocol?
    private nonisolated(unsafe) var failToEndObserver: NSObjectProtocol?
    private nonisolated(unsafe) var stalledObserver: NSObjectProtocol?
    private nonisolated(unsafe) var interruptionObserver: NSObjectProtocol?
    private nonisolated(unsafe) var routeChangeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var backgroundObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlStatusObservation: NSKeyValueObservation?
    private nonisolated(unsafe) var activeAssetLoader: (any AudioStreamAssetLoader)?
    private var volumeFadeTask: Task<Void, Never>?
    private let stallDetector = PlaybackStallDetector()
    private var midStreamStallTask: Task<Void, Never>?
    private var stablePlaybackResetTask: Task<Void, Never>?
    private let sessionStorageKey = "GlassMusic.playbackSession.v1"

    private struct PlaybackSessionSnapshot: Codable {
        var queue: [Track]
        var currentIndex: Int
        var position: TimeInterval
        var repeatModeRaw: String
        var shuffleEnabled: Bool
    }
    private var sleepTimer: Timer?
    private var loadGeneration: Int = 0
    private var loadTask: Task<Void, Never>?
    private var activeExtendTask: Task<Int, Never>?
    private var lyricsTask: Task<Void, Never>?
    private var artworkTask: Task<Void, Never>?
    private var posterTask: Task<Void, Never>?
    private var durationTask: Task<Void, Never>?
    private var playbackWatchdogTask: Task<Void, Never>?
    private var autoSkipTask: Task<Void, Never>?
    private var transientErrorDismissTask: Task<Void, Never>?
    private var pendingResumeAt: TimeInterval?
    private var userDidSeekNearEnd = false
    private var pendingPinCandidate: (candidate: AudioService.AudioCandidate, track: Track)?
    private struct SourceSnapshot {
        let audio: ResolvedAudio
        let candidateID: String?
        let title: String?
        let artist: String?
        let resumeAt: TimeInterval?
    }
    private var currentResolvedAudio: ResolvedAudio?
    private var rollbackSnapshot: SourceSnapshot?
    private static let lyricsOffsetStoreKey = "GlassMusic.lyricsOffsetByTrack"
    private var failedSourcesForTrack: Set<AudioService.ResolvedSource> = []
    private var failedExtensionChannelsForTrack: Set<String> = []
    private var consecutiveFailedTracks: Int = 0
    private var currentItemTransientRetryCount: Int = 0
    private var nowPlayingArtwork: MPMediaItemArtwork?
    private var nowPlayingAnimatedArtwork: Any?
    private var nowPlayingArtworkTrackID: String?
    private var lastNowPlayingTrackID: String?
    private var lastNowPlayingISRC: String?
    private var lastNowPlayingLogKey: String?

    init() {
        activateAudioSession()
        UIApplication.shared.beginReceivingRemoteControlEvents()
        setupRemoteCommands()
        setupAudioSessionObservers()
        MusicHapticsEngine.shared.onSystemActiveNeedsResync = { [weak self] in
            self?.forceResyncNowPlayingForHaptics()
        }
        restorePlaybackSession()
    }

    deinit {
        for obs in [finishObserver, failToEndObserver, stalledObserver, interruptionObserver, routeChangeObserver, backgroundObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(obs)
        }
        activeAssetLoader?.cancelAll()
    }

    func savePlaybackSession() {
        guard !queue.isEmpty, queue.indices.contains(currentIndex) else { return }
        let maxSaved = 100
        let savedQueue: [Track]
        let savedIndex: Int
        if queue.count <= maxSaved {
            savedQueue = queue
            savedIndex = currentIndex
        } else {
            // Keep a window centered around currentIndex so track >= 100 restores accurately with its own position.
            let half = maxSaved / 2
            let start = max(0, min(currentIndex - half, queue.count - maxSaved))
            let end = min(queue.count, start + maxSaved)
            savedQueue = Array(queue[start..<end])
            savedIndex = currentIndex - start
        }
        let snapshot = PlaybackSessionSnapshot(
            queue: savedQueue,
            currentIndex: savedIndex,
            position: currentTime(),
            repeatModeRaw: repeatMode.rawValue,
            shuffleEnabled: shuffleEnabled
        )
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: sessionStorageKey)
        }
    }

    private func restorePlaybackSession() {
        guard let data = UserDefaults.standard.data(forKey: sessionStorageKey),
              let snapshot = try? JSONDecoder().decode(PlaybackSessionSnapshot.self, from: data),
              !snapshot.queue.isEmpty,
              snapshot.queue.indices.contains(snapshot.currentIndex) else {
            return
        }
        queue = snapshot.queue
        currentIndex = snapshot.currentIndex
        currentTrack = snapshot.queue[snapshot.currentIndex]
        repeatMode = RepeatMode(rawValue: snapshot.repeatModeRaw) ?? .off
        shuffleEnabled = snapshot.shuffleEnabled
        if snapshot.position > 2 {
            pendingResumeAt = snapshot.position
        }
        updateNowPlaying()
    }

    private func activateAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            try session.setActive(true)
        } catch {
            // Audio session setup is best-effort on launch/resume.
        }
    }

    private func cancelAuxiliaryTasks() {
        lyricsTask?.cancel()
        lyricsTask = nil
        artworkTask?.cancel()
        artworkTask = nil
        posterTask?.cancel()
        posterTask = nil
        durationTask?.cancel()
        durationTask = nil
        playbackWatchdogTask?.cancel()
        playbackWatchdogTask = nil
        midStreamStallTask?.cancel()
        midStreamStallTask = nil
        stablePlaybackResetTask?.cancel()
        stablePlaybackResetTask = nil
    }

    private func detachCurrentPlayerItem() {
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlStatusObservation?.invalidate()
        timeControlStatusObservation = nil
        midStreamStallTask?.cancel()
        midStreamStallTask = nil
        stablePlaybackResetTask?.cancel()
        stablePlaybackResetTask = nil
        if let observer = finishObserver {
            NotificationCenter.default.removeObserver(observer)
            finishObserver = nil
        }
        if let observer = failToEndObserver {
            NotificationCenter.default.removeObserver(observer)
            failToEndObserver = nil
        }
        if let observer = stalledObserver {
            NotificationCenter.default.removeObserver(observer)
            stalledObserver = nil
        }
        player.pause()
        player.currentItem?.asset.cancelLoading()
        activeAssetLoader?.cancelAll()
        activeAssetLoader = nil
    }

    var duration: TimeInterval {
        guard let item = player.currentItem else { return currentTrack?.duration ?? 0 }
        let seconds = item.duration.seconds
        if seconds.isFinite, seconds > 0 {
            return seconds
        }
        if assetDuration > 0 {
            return assetDuration
        }
        return currentTrack?.duration ?? 0
    }

    func currentTime() -> TimeInterval {
        let seconds = player.currentTime().seconds
        return seconds.isFinite && seconds >= 0 ? seconds : 0
    }

    func currentLineIndex(lookahead: TimeInterval = 0) -> Int? {
        LyricParser.lineIndex(at: currentTime() + lyricsOffset + lookahead, in: lyricLines)
    }

    // MARK: - Queue / playback

    func play(track: Track, in list: [Track]) async {
        let index = list.firstIndex(of: track) ?? 0
        queue = list
        currentIndex = index
        autoPlayAddedIDs = []
        if shuffleEnabled {
            rebuildShuffleOrder(anchoring: index)
        }
        healQueueArtwork()
        await startLoadCurrent()
    }

    /// 关闭无限续播时移除队列中已追加的自动推荐曲目（不影响当前播放与用户手动队列）。
    func discardAutoPlayTracks() {
        guard !autoPlayAddedIDs.isEmpty else { return }
        var indicesToRemove = IndexSet()
        for (idx, t) in queue.enumerated() where idx != currentIndex && autoPlayAddedIDs.contains(t.id) {
            indicesToRemove.insert(idx)
        }
        if !indicesToRemove.isEmpty { removeFromQueue(at: indicesToRemove) }
        autoPlayAddedIDs = []
    }

    private var artworkHealTask: Task<Void, Never>?

    /// 队列封面预取与修复：预热即将播放的封面，并为缺失/被清空占位封面的曲目按「歌名+歌手」回填正确专辑封面。
    /// 限制为当前播放位置附近最多 8 首、2 并发，避免加载长歌单时突发数十次 iTunes 请求触发限流。
    func healQueueArtwork(maxCount: Int = 8) {
        let startIdx = max(0, currentIndex)
        let upcomingURLs = queue.dropFirst(startIdx).prefix(24).compactMap(\.artworkURL)
        ArtworkImageCache.shared.prefetch(Array(upcomingURLs))
        let orderedSlice = Array(queue.dropFirst(startIdx)) + Array(queue.prefix(startIdx))
        let targets: [(String, String, String)] = orderedSlice
            .filter { $0.artworkURL == nil }
            .prefix(maxCount)
            .map { ($0.id, $0.displayTitle, $0.displayArtist) }
        guard !targets.isEmpty else { return }
        artworkHealTask?.cancel()
        artworkHealTask = Task { [weak self] in
            await withTaskGroup(of: (String, URL?).self) { group in
                var iterator = targets.makeIterator()
                var active = 0
                while active < 2, let t = iterator.next() {
                    group.addTask { (t.0, await ArtworkImageCache.shared.backfillArtworkURL(title: t.1, artist: t.2)) }
                    active += 1
                }
                for await (id, url) in group {
                    if Task.isCancelled { break }
                    if let url { self?.applyArtwork(url, toTrackID: id) }
                    if let t = iterator.next() {
                        group.addTask { (t.0, await ArtworkImageCache.shared.backfillArtworkURL(title: t.1, artist: t.2)) }
                    }
                }
            }
        }
    }

    private func applyArtwork(_ url: URL, toTrackID id: String) {
        ArtworkImageCache.shared.prefetch([url])
        for i in queue.indices where queue[i].id == id && queue[i].artworkURL == nil {
            queue[i].artworkURL = url
        }
        if currentTrack?.id == id, currentTrack?.artworkURL == nil {
            currentTrack?.artworkURL = url
        }
    }

    var remainingUpcomingCount: Int {
        guard !queue.isEmpty else { return 0 }
        if shuffleEnabled, shuffleOrder.count == queue.count {
            return max(0, shuffleOrder.count - 1 - shuffleCursor)
        }
        return max(0, queue.count - 1 - currentIndex)
    }

    /// Extends the playback queue with similar recommended tracks when approaching the end (or when forced).
    /// Coalesces concurrent calls by awaiting any in-flight extension task so end-of-track playback never races and pauses.
    @discardableResult
    func extendQueueIfNeeded(seed: Track? = nil, force: Bool = false) async -> Int {
        guard let seedTrack = seed ?? currentTrack else { return 0 }
        // 无限续播只在歌单/专辑/队列已播到最后一首时才启用，避免与歌单顺序对冲。
        guard force || (autoPlayEnabled && repeatMode != .one && remainingUpcomingCount == 0) else { return 0 }
        if let existingTask = activeExtendTask {
            return await existingTask.value
        }

        let task = Task<Int, Never> { @MainActor [weak self] in
            guard let self else { return 0 }
            self.isExtendingQueue = true
            defer {
                self.isExtendingQueue = false
                self.activeExtendTask = nil
            }

            let existingIDs = Set(self.queue.map(\.id))
            let existingKeys = Set(self.queue.map { AutoRecommendEngine.titleKey(for: $0) })

            let fetched: [Track]
            if let provider = self.relatedTracksProvider {
                fetched = await provider(seedTrack, existingIDs, existingKeys)
            } else {
                fetched = await AutoRecommendEngine.fetchRelatedTracks(
                    seed: seedTrack,
                    excludingIDs: existingIDs,
                    excludingTitleKeys: existingKeys,
                    limit: 8
                )
            }

            let currentIDs = Set(self.queue.map(\.id))
            var filtered = fetched.filter { track in
                guard !currentIDs.contains(track.id) else { return false }
                if let blocked = self.isTrackBlocked, blocked(track) { return false }
                return true
            }
            guard !filtered.isEmpty else { return 0 }
            // 推荐曲目常被统一套上电台歌单封面/种子曲封面，先清空再按单曲回填。
            if let ph = SpotifyService.detectPlaceholderArtworkURL(in: filtered) {
                for i in filtered.indices where filtered[i].artworkURL?.absoluteString == ph { filtered[i].artworkURL = nil }
            }
            if let seedArt = seedTrack.artworkURL {
                for i in filtered.indices where filtered[i].artworkURL == seedArt && filtered[i].album != seedTrack.album {
                    filtered[i].artworkURL = nil
                }
            }

            let startIdx = self.queue.count
            self.queue.append(contentsOf: filtered)
            for t in filtered {
                self.autoPlayAddedIDs.insert(t.id)
            }
            if self.shuffleEnabled {
                if self.shuffleOrder.count == startIdx {
                    let newIndices = Array(startIdx..<self.queue.count)
                    self.shuffleOrder.append(contentsOf: newIndices)
                } else {
                    self.rebuildShuffleOrder(anchoring: self.currentIndex)
                }
            }
            await AppLogger.shared.log(.player, "Autoplay extended queue by +\(filtered.count) tracks (seed: \(seedTrack.displayTitle))")
            self.healQueueArtwork()
            return filtered.count
        }
        activeExtendTask = task
        return await task.value
    }

    /// Reorders manual upcoming tracks via drag-and-drop in QueueSheet (Apple Music Playing Next).
    func moveUpcomingTrack(entries: [(queueIndex: Int, track: Track)], fromOffsets source: IndexSet, toOffset destination: Int) {
        guard !entries.isEmpty else { return }
        if shuffleEnabled, shuffleOrder.count == queue.count {
            let startCursor = shuffleCursor + 1
            guard startCursor < shuffleOrder.count else { return }
            let targetOrderIndices = entries.compactMap { entry in
                shuffleOrder[startCursor...].firstIndex(of: entry.queueIndex)
            }
            guard targetOrderIndices.count == entries.count else { return }
            var reorderedQueueIndices = entries.map(\.queueIndex)
            reorderedQueueIndices.move(fromOffsets: source, toOffset: destination)
            for (slot, newQueueIdx) in zip(targetOrderIndices, reorderedQueueIndices) {
                shuffleOrder[slot] = newQueueIdx
            }
        } else {
            let slots = entries.map(\.queueIndex)
            guard slots.allSatisfy({ queue.indices.contains($0) }) else { return }
            var reorderedTracks = entries.map(\.track)
            reorderedTracks.move(fromOffsets: source, toOffset: destination)
            for (slot, track) in zip(slots, reorderedTracks) {
                queue[slot] = track
            }
        }
        savePlaybackSession()
        updateNowPlaying()
    }

    /// Clears all tracks after the currently playing song (Apple Music Playing Next "Clear" action).
    func clearUpcomingQueue() {
        guard let current = currentTrack, queue.indices.contains(currentIndex) else { return }
        queue = [current]
        currentIndex = 0
        autoPlayAddedIDs = []
        if shuffleEnabled {
            shuffleOrder = [0]
            shuffleCursor = 0
        }
        savePlaybackSession()
        updateNowPlaying()
    }

    /// Starts an Apple Music-style infinite radio station seeded from a single track.
    func startRadio(from seed: Track) async {
        autoPlayEnabled = true
        repeatMode = .off
        await play(track: seed, in: [seed])
        _ = await extendQueueIfNeeded(seed: seed, force: true)
    }

    /// Replaces auto-recommended tail tracks with a fresh batch seeded from the current track.
    func refreshAutoPlayRecommendations() async {
        guard let current = currentTrack else { return }
        // Remove previously auto-appended upcoming items (never remove current track)
        let keepIDs = Set([current.id])
        var indicesToRemove = IndexSet()
        for (idx, t) in queue.enumerated() where idx != currentIndex && autoPlayAddedIDs.contains(t.id) && !keepIDs.contains(t.id) {
            indicesToRemove.insert(idx)
        }
        if !indicesToRemove.isEmpty {
            removeFromQueue(at: indicesToRemove)
        }
        autoPlayAddedIDs = []
        _ = await extendQueueIfNeeded(seed: current, force: true)
    }

    func setShuffleAlgorithm(_ algorithm: ShuffleAlgorithm) {
        shuffleAlgorithm = algorithm
        if !shuffleEnabled {
            shuffleEnabled = true
        }
    }

    func reshuffleQueue() {
        guard !queue.isEmpty else { return }
        if !shuffleEnabled {
            shuffleEnabled = true
        } else {
            rebuildShuffleOrder(anchoring: currentIndex)
        }
    }

    private func rebuildShuffleOrder(anchoring index: Int) {
        guard !queue.isEmpty else {
            shuffleOrder = []
            shuffleCursor = 0
            return
        }
        let liked = likedTrackIDsProvider?() ?? []
        let recent = recentTrackIDsProvider?() ?? []
        shuffleOrder = ShuffleEngine.generateOrder(
            tracks: queue,
            currentIndex: index,
            algorithm: shuffleAlgorithm,
            likedIDs: liked,
            recentIDs: recent
        )
        shuffleCursor = 0
    }

    /// Returns the ordered list of upcoming tracks reflecting the active shuffle algorithm.
    var upcomingQueueEntries: [(queueIndex: Int, track: Track)] {
        guard !queue.isEmpty else { return [] }
        if shuffleEnabled, shuffleOrder.count == queue.count {
            let tail = shuffleOrder.dropFirst(min(shuffleCursor + 1, shuffleOrder.count))
            return tail.compactMap { idx in
                guard queue.indices.contains(idx) else { return nil }
                return (idx, queue[idx])
            }
        }
        guard currentIndex + 1 < queue.count else { return [] }
        return ((currentIndex + 1)..<queue.count).map { ($0, queue[$0]) }
    }

    func jumpToQueueIndex(_ targetIndex: Int) async {
        guard queue.indices.contains(targetIndex) else { return }
        consecutiveFailedTracks = 0
        autoSkipTask?.cancel()
        currentIndex = targetIndex
        if shuffleEnabled {
            if let pos = shuffleOrder.firstIndex(of: targetIndex) {
                shuffleCursor = pos
            } else {
                rebuildShuffleOrder(anchoring: targetIndex)
            }
        }
        await startLoadCurrent()
    }

    /// Re-resolves the currently loaded track immediately when the user changes audio source priority.
    func reloadCurrentTrackWithNewPriority() {
        guard let track = currentTrack else { return }
        PinnedSourceStore.unpin(for: track)
        consecutiveFailedTracks = 0
        autoSkipTask?.cancel()
        Task { await startLoadCurrent() }
    }

    /// Starts source switching on the manager's own lifecycle task so dismissing the sheet never cancels it.
    func startSwitchSource(to candidate: AudioService.AudioCandidate) {
        loadGeneration += 1
        let generation = loadGeneration
        loadTask?.cancel()
        playbackWatchdogTask?.cancel()
        loadTask = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.switchSource(to: candidate, generation: generation)
        }
    }

    func switchSource(to candidate: AudioService.AudioCandidate) async {
        loadGeneration += 1
        let generation = loadGeneration
        loadTask?.cancel()
        playbackWatchdogTask?.cancel()
        await switchSource(to: candidate, generation: generation)
    }

    private func switchSource(to candidate: AudioService.AudioCandidate, generation: Int) async {
        guard let track = currentTrack else { return }
        let resumeAt = currentTime()
        if let prev = currentResolvedAudio, resolveError == nil {
            rollbackSnapshot = SourceSnapshot(
                audio: prev,
                candidateID: currentSourceCandidateID,
                title: currentSourceTitle,
                artist: currentSourceArtist,
                resumeAt: resumeAt > 2 ? resumeAt : nil
            )
        } else {
            rollbackSnapshot = nil
        }
        autoSkipTask?.cancel()
        consecutiveFailedTracks = 0
        isResolving = true
        resolveError = nil
        statusObservation?.invalidate()
        statusObservation = nil
        player.pause()
        await AppLogger.shared.log(.player, "Switching source for '\(track.title)' -> \(candidate.source.label)")
        let result = await AudioService.resolveCandidate(candidate, expectedDuration: track.duration)
        guard generation == loadGeneration, !Task.isCancelled else { return }
        guard let resolved = result.audio else {
            let msg = "切换至 \(candidate.source.label) 失败：\(result.failureReason ?? "请尝试其他候选音源")"
            if rollbackSnapshot != nil {
                rollbackToPreviousSource(reason: msg, generation: generation)
                return
            }
            isResolving = false
            isPlaying = false
            resolveError = msg
            return
        }
        // Defer pinning until AVPlayer confirms readyToPlay so broken CDN nodes never get permanently pinned.
        pendingPinCandidate = (candidate, track)
        currentSourceCandidateID = candidate.id
        currentSourceTitle = candidate.title
        currentSourceArtist = candidate.artist
        // When switching sources, re-fetch lyrics if none are loaded (e.g. noisy Bilibili/YouTube title missed earlier).
        if lyricLines.isEmpty {
            lyricsTask?.cancel()
            let cleanTrack = Track(
                id: track.id,
                title: ArtistNormalizer.cleanTitleForSearch(track.title),
                artist: ArtistNormalizer.primaryArtist(from: track.artist),
                album: track.album,
                duration: candidate.duration ?? track.duration,
                artworkURL: track.artworkURL
            )
            lyricsTask = Task { [weak self] in
                let lyrics = await LyricsService.fetch(for: cleanTrack)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.loadGeneration == generation, self.currentTrack?.id == track.id else { return }
                    self.lyricLines = lyrics.lines
                    self.lyricsSynced = lyrics.isSynced
                    self.lyricsSourceName = lyrics.sourceName
                    self.lyricsHasTranslation = lyrics.hasTranslation
                    self.lyricsSourceDuration = lyrics.sourceDuration
                    self.lyricsSyncReport = LyricSyncDetector.analyze(
                        lines: lyrics.lines,
                        audioDuration: self.duration > 0 ? self.duration : candidate.duration ?? track.duration,
                        lyricSourceDuration: lyrics.sourceDuration
                    )
                }
            }
        }
        attachAndPlay(
            resolved: resolved,
            generation: generation,
            resumeAt: resumeAt > 2 ? resumeAt : nil,
            allowAutoFallback: false
        )
    }

    nonisolated private static func describePlaybackError(_ error: Error?, item: AVPlayerItem?) -> String {
        guard let error else { return "音频流加载失败" }
        let ns = error as NSError
        var detailParts: [String] = ["\(ns.domain):\(ns.code)"]
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            detailParts.append("under=\(underlying.domain):\(underlying.code)")
        }
        if let lastEvent = item?.errorLog()?.events.last {
            var ev = "log=\(lastEvent.errorDomain):\(lastEvent.errorStatusCode)"
            if let comment = lastEvent.errorComment, !comment.isEmpty {
                ev += "(\(String(comment.prefix(60))))"
            }
            detailParts.append(ev)
        }
        return "\(error.localizedDescription) [\(detailParts.joined(separator: ", "))]"
    }

    private func attachAndPlay(
        resolved: ResolvedAudio,
        generation: Int,
        resumeAt: TimeInterval?,
        allowAutoFallback: Bool,
        isTransientRetry: Bool = false,
        prewarmedItem: AVPlayerItem? = nil,
        prewarmedLoader: (any AudioStreamAssetLoader)? = nil
    ) {
        guard generation == loadGeneration else { return }
        if !isTransientRetry {
            currentItemTransientRetryCount = 0
        }
        activateAudioSession()
        userDidSeekNearEnd = false
        resolvedSource = resolved.source
        resolvedProviderDetail = resolved.providerDetail
        if let cid = resolved.candidateID, !cid.isEmpty {
            currentSourceCandidateID = cid
        }
        if let title = resolved.sourceTitle, !title.isEmpty {
            currentSourceTitle = title
        }
        if let artist = resolved.sourceArtist, !artist.isEmpty {
            currentSourceArtist = artist
        }
        currentResolvedAudio = resolved
        lastResolvedURL = resolved.url
        lastResolvedHeaders = resolved.headers
        detachCurrentPlayerItem()
        AudioSpectrumEngine.shared.reset()
        let needsDashProxy = resolved.providerDetail.hasPrefix("bili-dash:")
            || resolved.providerDetail.contains("bilibili-dash")
            || resolved.url.pathExtension.lowercased() == "m4s"
            || resolved.url.absoluteString.lowercased().contains(".m4s")
        let needsYouTubeProxy = YouTubeStreamAssetLoader.shouldProxy(resolved)
        let item: AVPlayerItem
        if let readyItem = prewarmedItem {
            activeAssetLoader = prewarmedLoader
            item = readyItem
        } else {
            let asset: AVURLAsset
            if needsDashProxy, let proxied = BilibiliDashAssetLoader.makeAsset(for: resolved.url, headers: resolved.headers) {
                activeAssetLoader = proxied.loader
                asset = proxied.asset
            } else if needsYouTubeProxy, let proxied = YouTubeStreamAssetLoader.makeAsset(for: resolved.url, headers: resolved.headers) {
                activeAssetLoader = proxied.loader
                asset = proxied.asset
            } else {
                asset = resolved.headers.isEmpty
                    ? AVURLAsset(url: resolved.url)
                    : AVURLAsset(url: resolved.url, options: ["AVURLAssetHTTPHeaderFieldsKey": resolved.headers])
            }
            item = AVPlayerItem(asset: asset)
        }
        AudioSpectrumEngine.attachTapIfSupported(
            to: item,
            source: resolved.source,
            format: resolved.format,
            isDashProxied: needsDashProxy
        )
        player.volume = targetVolume(for: resolved.source)
        // 平衡起播延迟与前向缓冲：YouTube itag=18 包含视频轨，设较小前向缓冲加速首播起音
        item.preferredForwardBufferDuration = resolved.source == .youtube ? 3.0 : 8.0
        player.automaticallyWaitsToMinimizeStalling = true
        pendingResumeAt = resumeAt
        stallDetector.resetForNewTrack(gracePeriod: 4.0)
        let enableStallFallback = allowAutoFallback && autoStallFallbackEnabled && resolved.source != .local && resolved.source != .demo
        if enableStallFallback {
            stalledObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemPlaybackStalled,
                object: item,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.loadGeneration == generation,
                          self.player.currentItem === item, self.isPlaying else { return }
                    await self.handleMidStreamStallSignal(
                        generation: generation,
                        source: resolved.source,
                        allowAutoFallback: allowAutoFallback
                    )
                }
            }
        }
        // Always observe timeControlStatus so NowPlaying playbackRate & elapsed time align
        // on the exact millisecond AVPlayer begins audible rendering (required by Apple Music Haptics).
        timeControlStatusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] observedPlayer, _ in
            let status = observedPlayer.timeControlStatus
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == generation,
                      self.player.currentItem === item else { return }
                if status == .waitingToPlayAtSpecifiedRate {
                    MusicHapticsEngine.shared.setAudiblyPlaying(false)
                    self.updateNowPlaying()
                    if enableStallFallback && self.isPlaying && self.currentTime() >= 0.5 {
                        await self.handleMidStreamStallSignal(
                            generation: generation,
                            source: resolved.source,
                            allowAutoFallback: allowAutoFallback
                        )
                    }
                } else if status == .playing {
                    MusicHapticsEngine.shared.setAudiblyPlaying(self.isPlaying)
                    self.updateNowPlaying()
                    if enableStallFallback {
                        self.midStreamStallTask?.cancel()
                        self.midStreamStallTask = nil
                        self.stallDetector.notePlayingTick()
                        self.stablePlaybackResetTask?.cancel()
                        let resetSeconds = self.stallDetector.configuration.stableResetDuration
                        self.stablePlaybackResetTask = Task { @MainActor [weak self] in
                            try? await Task.sleep(nanoseconds: UInt64(resetSeconds * 1_000_000_000))
                            guard !Task.isCancelled, let self,
                                  self.loadGeneration == generation,
                                  self.player.timeControlStatus == .playing else { return }
                            let cleared = self.stallDetector.notePlayingTick()
                            if cleared > 0 {
                                await AppLogger.shared.log(.player, "连续流畅播放 \(Int(resetSeconds))s，已清零卡顿计数（\(cleared)）")
                            }
                        }
                    }
                }
            }
        }
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
            if observedItem.status == .readyToPlay {
                // Disable video tracks on muxed progressive MP4 streams (e.g. YouTube itag=18 / Bilibili)
                // so iOS routes pure audio playback without video decode overhead or Music Haptics interference.
                for playerTrack in observedItem.tracks {
                    if playerTrack.assetTrack?.mediaType == .video {
                        playerTrack.isEnabled = false
                    }
                }
                Task { @MainActor [weak self] in
                    guard let self, self.loadGeneration == generation else { return }
                    self.consecutiveFailedTracks = 0
                    self.rollbackSnapshot = nil
                    self.updateNowPlaying()
                    // 当前曲目起播就绪后，自动在后台静默提前解析并预缓冲下一首
                    self.scheduleNextTrackPrewarm()
                    if resolved.source == .youtube {
                        // 仅在稳定播放 ≥20s 后才视为成功，避免“起播即断流”反复清零熔断计数
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(nanoseconds: UInt64(YouTubeStreamCircuitBreaker.stableSuccessSeconds * 1_000_000_000))
                            guard let self, self.loadGeneration == generation,
                                  self.player.currentItem === item,
                                  self.player.timeControlStatus == .playing else { return }
                            YouTubeStreamCircuitBreaker.shared.recordSuccess()
                        }
                    }
                    if let pending = self.pendingPinCandidate, pending.track.id == self.currentTrack?.id {
                        PinnedSourceStore.pin(candidate: pending.candidate, for: pending.track)
                        self.pendingPinCandidate = nil
                    }
                    if let targetSeconds = self.pendingResumeAt {
                        self.pendingResumeAt = nil
                        let target = CMTime(seconds: targetSeconds, preferredTimescale: 600)
                        await self.player.seek(to: target)
                        self.updateNowPlaying()
                    }
                }
            } else if observedItem.status == .failed {
                let rawError = observedItem.error
                let isTransient = AudioService.isTransientNetworkError(rawError)
                Task { @MainActor [weak self] in
                    guard let self, self.loadGeneration == generation else { return }
                    let errMsg = Self.describePlaybackError(rawError, item: self.player.currentItem)
                    if isTransient && resolved.source != .local && resolved.source != .demo && self.currentItemTransientRetryCount < 1 {
                        self.currentItemTransientRetryCount += 1
                        let resumePos = self.pendingResumeAt ?? (self.currentTime() > 1 ? self.currentTime() : nil)
                        let retryAction = Self.transientRetryAction(
                            source: resolved.source,
                            wasPrewarmed: prewarmedItem != nil
                        )
                        await AppLogger.shared.log(
                            .player,
                            "Transient playback error (\(resolved.source.label)): \(errMsg) — retrying once (\(retryAction.logLabel))"
                        )
                        // Pre-warmed items can hit stale idle CDN sockets (-1005) on track switch;
                        // do not penalize the circuit breaker until a fresh connection retry also fails.
                        if resolved.source == .youtube && prewarmedItem == nil {
                            if YouTubeStreamCircuitBreaker.shared.recordFailure() {
                                let cooldown = Int(YouTubeStreamCircuitBreaker.shared.currentCooldownSeconds)
                                await AppLogger.shared.log(.audio, "YouTube stream circuit breaker tripped (transient failures >= \(YouTubeStreamCircuitBreaker.failureThreshold)) — demoting YouTube behind Bilibili for \(cooldown)s")
                            }
                        }
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        guard self.loadGeneration == generation else { return }
                        var retryResolved = resolved
                        if retryAction == .reResolveFreshStream {
                            if let fresh = await AudioService.refreshYouTubeStream(for: resolved) {
                                guard self.loadGeneration == generation else { return }
                                retryResolved = fresh
                            } else {
                                guard self.loadGeneration == generation else { return }
                                await self.handleItemFailed(
                                    generation: generation,
                                    source: resolved.source,
                                    reason: errMsg,
                                    allowAutoFallback: allowAutoFallback
                                )
                                return
                            }
                        }
                        self.attachAndPlay(
                            resolved: retryResolved,
                            generation: generation,
                            resumeAt: resumePos,
                            allowAutoFallback: allowAutoFallback,
                            isTransientRetry: true
                        )
                        return
                    }
                    await self.handleItemFailed(
                        generation: generation,
                        source: resolved.source,
                        reason: errMsg,
                        allowAutoFallback: allowAutoFallback
                    )
                }
            }
        }
        finishObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == generation, self.player.currentItem === item else { return }
                await self.handleFinished(generation: generation, source: resolved.source, allowAutoFallback: allowAutoFallback)
            }
        }
        failToEndObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main) { [weak self] note in
            let rawError = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            let isTransient = AudioService.isTransientNetworkError(rawError)
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == generation, self.player.currentItem === item else { return }
                let errMsg = rawError != nil ? Self.describePlaybackError(rawError, item: self.player.currentItem) : "播放中途断流"
                if isTransient && resolved.source != .local && resolved.source != .demo && self.currentItemTransientRetryCount < 1 {
                    self.currentItemTransientRetryCount += 1
                    let resumePos = self.currentTime() > 1 ? self.currentTime() : self.pendingResumeAt
                    await AppLogger.shared.log(.player, "Transient mid-stream error (\(resolved.source.label)): \(errMsg) — retrying once")
                    if resolved.source == .youtube { YouTubeStreamCircuitBreaker.shared.recordFailure() }
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    guard self.loadGeneration == generation else { return }
                    var retryResolved = resolved
                    if resolved.source == .youtube {
                        if let fresh = await AudioService.refreshYouTubeStream(for: resolved) {
                            guard self.loadGeneration == generation else { return }
                            retryResolved = fresh
                        } else {
                            guard self.loadGeneration == generation else { return }
                            await self.handleItemFailed(
                                generation: generation,
                                source: resolved.source,
                                reason: errMsg,
                                allowAutoFallback: allowAutoFallback
                            )
                            return
                        }
                    }
                    self.attachAndPlay(
                        resolved: retryResolved,
                        generation: generation,
                        resumeAt: resumePos,
                        allowAutoFallback: allowAutoFallback,
                        isTransientRetry: true
                    )
                    return
                }
                await self.handleItemFailed(
                    generation: generation,
                    source: resolved.source,
                    reason: errMsg,
                    allowAutoFallback: allowAutoFallback
                )
            }
        }
        player.replaceCurrentItem(with: item)
        durationTask?.cancel()
        durationTask = Task { [weak self] in
            if let assetSeconds = try? await item.asset.load(.duration).seconds,
               assetSeconds.isFinite, assetSeconds > 0 {
                await MainActor.run {
                    guard let self, self.loadGeneration == generation, self.player.currentItem === item else { return }
                    self.assetDuration = assetSeconds
                    if !self.lyricLines.isEmpty {
                        self.lyricsSyncReport = LyricSyncDetector.analyze(
                            lines: self.lyricLines,
                            audioDuration: assetSeconds,
                            lyricSourceDuration: self.lyricsSourceDuration
                        )
                        if self.lyricsSyncReport.isSuspicious,
                           !self.hasManuallySelectedLyrics,
                           !self.hasAutoRematchedLyricsForCurrentTrack,
                           let track = self.currentTrack {
                            self.hasAutoRematchedLyricsForCurrentTrack = true
                            self.scheduleRealDurationLyricsAutoRematch(
                                track: track,
                                realDuration: assetSeconds,
                                generation: generation
                            )
                        }
                    }
                    self.updateNowPlaying()
                    // Reject 30s/45s VIP preview clips disguised as full songs (when track metadata expects >= 75s).
                    if allowAutoFallback,
                       resolved.source != .local && resolved.source != .demo,
                       let expected = self.currentTrack?.duration,
                       expected >= 75,
                       (assetSeconds <= 55 || assetSeconds < expected * 0.55) {
                        let failedTrack = self.currentTrack
                        Task {
                            await BestSourceMemory.shared.invalidate(track: failedTrack, source: resolved.source)
                            await self.handleItemFailed(
                                generation: generation,
                                source: resolved.source,
                                reason: "检测到试听片段（仅 \(Int(assetSeconds)) 秒），自动切换完整音源",
                                allowAutoFallback: true
                            )
                        }
                    }
                }
            }
        }
        let fadeDuration = crossfadeDuration > 0 ? min(crossfadeDuration, 5.0) : 0.18
        let targetVol = targetVolume(for: resolved.source)
        fadePlayerVolume(from: crossfadeDuration > 0 ? 0.02 : min(0.15, targetVol), to: targetVol, duration: fadeDuration)
        player.play()
        isPlaying = true
        isResolving = false
        if let track = currentTrack {
            lyricsOffset = storedLyricsOffset(for: track, candidateID: resolved.candidateID) ?? 0
        }
        updateNowPlaying()

        // Startup watchdog: 5s fail-fast when YouTube receives 0 bytes; if bytes are actively flowing
        // (e.g. muxed itag=18 video/mp4 buffering), grant an extra 5s (10s total) before failing over.
        playbackWatchdogTask?.cancel()
        if resolved.source != .local && resolved.source != .demo {
            let watchdogSeconds: UInt64 = resolved.source == .youtube ? 5 : 8
            playbackWatchdogTask = Task<Void, Never> { [weak self] in
                try? await Task.sleep(nanoseconds: watchdogSeconds * 1_000_000_000)
                guard !Task.isCancelled else { return }
                let shouldExtend: Bool = await MainActor.run { [weak self] in
                    guard let self, self.loadGeneration == generation, self.isPlaying else { return false }
                    guard resolved.source == .youtube else { return false }
                    let currentItem = self.player.currentItem
                    let stalled = (currentItem?.status != .readyToPlay)
                        || (self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate && self.currentTime() < 0.2)
                    guard stalled else { return false }
                    return self.activeAssetLoader?.hasActiveTransfer == true
                }
                var finalTimeoutSeconds = watchdogSeconds
                if shouldExtend {
                    finalTimeoutSeconds = watchdogSeconds + 5
                    try? await Task.sleep(nanoseconds: 5 * 1_000_000_000)
                    guard !Task.isCancelled else { return }
                }
                await MainActor.run {
                    guard let self, self.loadGeneration == generation, self.isPlaying else { return }
                    let currentItem = self.player.currentItem
                    let stalled = (currentItem?.status != .readyToPlay)
                        || (self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate && self.currentTime() < 0.2)
                    if stalled {
                        let loaderDetail = (self.activeAssetLoader as? YouTubeStreamAssetLoader)?.transferSummary
                        let suffix = loaderDetail.map { " [\($0)]" } ?? ""
                        Task {
                            await self.handleItemFailed(
                                generation: generation,
                                source: resolved.source,
                                reason: "缓冲超时（\(finalTimeoutSeconds)秒无音频流响应）\(suffix)",
                                allowAutoFallback: allowAutoFallback
                            )
                        }
                    }
                }
            }
        }
    }

    func retryCurrentTrack(preservingPosition: Bool = false) async {
        guard currentTrack != nil else { return }
        consecutiveFailedTracks = 0
        autoSkipTask?.cancel()
        let resume = preservingPosition ? max(0, currentTime()) : nil
        await startLoadCurrent(excludingSources: [], resumeAt: resume)
    }

    private func startLoadCurrent(
        excludingSources: Set<AudioService.ResolvedSource> = [],
        resumeAt: TimeInterval? = nil,
        preserveExcludedExtensionChannels: Bool = false
    ) async {
        loadGeneration += 1
        let generation = loadGeneration
        if excludingSources.isEmpty {
            failedSourcesForTrack = []
            if !preserveExcludedExtensionChannels {
                failedExtensionChannelsForTrack = []
            }
        }
        loadTask?.cancel()
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.loadCurrent(generation: generation, excludingSources: excludingSources, resumeAt: resumeAt)
        }
        loadTask = task
        await task.value
    }

    /// Pure hardware-mixer loudness normalization across sources (zero software DSP / zero static).
    /// Bilibili UGC audio is typically ~2-4 dB quieter than YouTube's -14 LUFS normalization,
    /// so we keep Bilibili at full 1.0 and attenuate YouTube/Piped slightly to balance perceived loudness.
    private func targetVolume(for source: AudioService.ResolvedSource?) -> Float {
        switch source {
        case .youtube, .piped:
            return 0.78
        default:
            return 1.0
        }
    }

    func playPause() {
        let nominalVolume = targetVolume(for: resolvedSource)
        if isPlaying {
            isPlaying = false
            stallDetector.notePaused()
            midStreamStallTask?.cancel()
            midStreamStallTask = nil
            fadePlayerVolume(from: player.volume, to: 0.0, duration: 0.09) { [weak self] in
                guard let self, !self.isPlaying else { return }
                self.player.pause()
                self.player.volume = nominalVolume
            }
            savePlaybackSession()
        } else if player.currentItem != nil {
            activateAudioSession()
            stallDetector.noteResumed()
            fadePlayerVolume(from: min(0.15, nominalVolume), to: nominalVolume, duration: 0.14)
            player.play()
            isPlaying = true
        } else if let track = currentTrack {
            let resume = pendingResumeAt
            Task {
                await startLoadCurrent(resumeAt: resume)
            }
        }
        updateNowPlaying()
    }

    /// Smoothly ramps AVPlayer.volume on MainActor to avoid clicks/pops on track switch or pause.
    private func fadePlayerVolume(
        from start: Float,
        to end: Float,
        duration: TimeInterval,
        completion: (@MainActor () -> Void)? = nil
    ) {
        volumeFadeTask?.cancel()
        guard duration > 0.01 else {
            player.volume = end
            completion?()
            return
        }
        player.volume = start
        let steps = 8
        let stepNs = UInt64((duration / Double(steps)) * 1_000_000_000)
        volumeFadeTask = Task<Void, Never> { @MainActor [weak self] in
            for i in 1...steps {
                try? await Task.sleep(nanoseconds: stepNs)
                guard !Task.isCancelled, let self else { return }
                let t = Float(i) / Float(steps)
                let eased = t * t * (3.0 - 2.0 * t)
                self.player.volume = start + (end - start) * eased
            }
            completion?()
        }
    }

    func next() {
        guard !queue.isEmpty else { return }
        consecutiveFailedTracks = 0
        autoSkipTask?.cancel()
        if repeatMode == .off && remainingUpcomingCount == 0 && autoPlayEnabled {
            let gen = loadGeneration
            Task { [weak self] in
                guard let self else { return }
                let added = await self.extendQueueIfNeeded(seed: self.currentTrack, force: true)
                guard self.loadGeneration == gen else { return }
                if added > 0 || self.queue.count > 1 {
                    self.advanceQueueIndex()
                    await self.startLoadCurrent()
                }
            }
            return
        }
        advanceQueueIndex()
        Task { await startLoadCurrent() }
    }

    private func advanceQueueIndex() {
        guard !queue.isEmpty else { return }
        if shuffleEnabled {
            if shuffleOrder.count != queue.count {
                rebuildShuffleOrder(anchoring: currentIndex)
            }
            var candidateCursor = shuffleCursor + 1
            var tried = 0
            while tried < shuffleOrder.count {
                if candidateCursor >= shuffleOrder.count {
                    rebuildShuffleOrder(anchoring: currentIndex)
                    candidateCursor = shuffleOrder.count > 1 ? 1 : 0
                }
                let qIdx = shuffleOrder[candidateCursor]
                if let blocked = isTrackBlocked, blocked(queue[qIdx]) {
                    candidateCursor += 1
                    tried += 1
                    continue
                }
                shuffleCursor = candidateCursor
                currentIndex = qIdx
                break
            }
        } else {
            currentIndex = nextPlayableIndex(after: currentIndex)
        }
    }

    private func scheduleAutoSkipIfPossible(generation: Int, failedTitle: String) {
        let maxAutoSkips = min(max(queue.count - 1, 0), 5)
        guard maxAutoSkips > 0, consecutiveFailedTracks < maxAutoSkips else { return }
        consecutiveFailedTracks += 1
        resolveError = "「\(failedTitle)」暂无可用音源，自动跳至下一首…"
        autoSkipTask?.cancel()
        autoSkipTask = Task<Void, Never> { [weak self] in
            try? await Task.sleep(nanoseconds: 750_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.loadGeneration == generation else { return }
                self.advanceQueueIndex()
                Task { await self.startLoadCurrent() }
            }
        }
    }

    /// 顺序播放时跳过黑名单里的歌（最多绕队列一圈，避免死循环）。
    private func nextPlayableIndex(after index: Int) -> Int {
        guard !queue.isEmpty else { return index }
        var candidate = (index + 1) % queue.count
        var tried = 0
        while tried < queue.count, let blocked = isTrackBlocked, blocked(queue[candidate]) {
            candidate = (candidate + 1) % queue.count
            tried += 1
        }
        return candidate
    }

    func previous() {
        guard !queue.isEmpty else { return }
        consecutiveFailedTracks = 0
        autoSkipTask?.cancel()
        if shuffleEnabled, shuffleOrder.count == queue.count, shuffleCursor > 0 {
            shuffleCursor -= 1
            currentIndex = shuffleOrder[shuffleCursor]
        } else {
            currentIndex = currentIndex == 0 ? queue.count - 1 : currentIndex - 1
        }
        Task { await startLoadCurrent() }
    }

    /// 从播放队列里删歌（队列页左滑删除）。删的是正在播的那首就播下一首。
    func removeFromQueue(at offsets: IndexSet) {
        guard !queue.isEmpty else { return }
        prewarmTask?.cancel()
        prewarmTask = nil
        prewarmTargetTrackID = nil
        prewarmedNext?.loader?.cancelAll()
        prewarmedNext = nil
        let removedIDs = Set(offsets.compactMap { queue.indices.contains($0) ? queue[$0].id : nil })
        autoPlayAddedIDs.subtract(removedIDs)
        let removedCurrent = offsets.contains(currentIndex)
        let removedBefore = offsets.filter { $0 < currentIndex }.count
        queue.remove(atOffsets: offsets)
        if queue.isEmpty {
            player.pause()
            isPlaying = false
            currentTrack = nil
            shuffleOrder = []
            shuffleCursor = 0
            updateNowPlaying()
            return
        }
        if removedCurrent {
            currentIndex = max(0, min(currentIndex - removedBefore, queue.count - 1))
            if shuffleEnabled { rebuildShuffleOrder(anchoring: currentIndex) }
            Task { await startLoadCurrent() }
        } else {
            currentIndex = max(currentIndex - removedBefore, 0)
            if shuffleEnabled { rebuildShuffleOrder(anchoring: currentIndex) }
        }
    }

    /// 下一首插播（Apple Music「下一首播放」）。若当前队列为空则直接播放。
    func playNext(_ track: Track) {
        if queue.isEmpty || currentTrack == nil {
            Task { await play(track: track, in: [track]) }
            return
        }
        let insertIndex = min(currentIndex + 1, queue.count)
        queue.insert(track, at: insertIndex)
        if shuffleEnabled {
            // Shift indices >= insertIndex and place the new track right after shuffleCursor.
            shuffleOrder = shuffleOrder.map { $0 >= insertIndex ? $0 + 1 : $0 }
            let nextCursor = min(shuffleCursor + 1, shuffleOrder.count)
            shuffleOrder.insert(insertIndex, at: nextCursor)
        }
    }

    /// 添加到队尾（Apple Music「最后播放」）。若当前队列为空则直接播放。
    func appendToQueue(_ track: Track) {
        if queue.isEmpty || currentTrack == nil {
            Task { await play(track: track, in: [track]) }
            return
        }
        let newIndex = queue.count
        queue.append(track)
        if shuffleEnabled {
            shuffleOrder.append(newIndex)
        }
    }

    /// 队列页拖拽调整顺序。
    func moveQueue(from source: IndexSet, to destination: Int) {
        let currentID = currentTrack?.id
        queue.move(fromOffsets: source, toOffset: destination)
        if let currentID, let newIdx = queue.firstIndex(where: { $0.id == currentID }) {
            currentIndex = newIdx
        }
        if shuffleEnabled {
            rebuildShuffleOrder(anchoring: currentIndex)
        }
    }

    // MARK: - Sleep timer （睡眠定时，到点暂停）

    func setSleepTimer(minutes: Int?) {
        sleepTimer?.invalidate()
        sleepTimer = nil
        guard let minutes, minutes > 0 else {
            sleepEndsAt = nil
            return
        }
        sleepEndsAt = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes * 60), repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.player.pause()
                self?.isPlaying = false
                self?.sleepEndsAt = nil
                self?.updateNowPlaying()
                GlassToastCenter.shared.show(
                    icon: "moon.stars.fill",
                    title: XiaomanCompanionStore.sleepTimerEndedMessage
                )
            }
        }
    }

    func seek(to seconds: TimeInterval) {
        let clamped = max(0, seconds)
        if duration > 30, clamped > duration * 0.8 {
            userDidSeekNearEnd = true
        }
        stallDetector.noteSeek()
        midStreamStallTask?.cancel()
        midStreamStallTask = nil
        let time = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: time)
        updateNowPlaying()
    }

    func setShuffle(_ enabled: Bool) {
        guard shuffleEnabled != enabled else { return }
        shuffleEnabled = enabled
        if enabled {
            rebuildShuffleOrder(anchoring: currentIndex)
        } else {
            shuffleOrder = []
            shuffleCursor = 0
        }
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    func adjustLyricsOffset(by delta: Double) {
        lyricsOffset = (lyricsOffset + delta).rounded(toPlaces: 1)
        if lyricsOffset > 12 { lyricsOffset = 12 }
        if lyricsOffset < -12 { lyricsOffset = -12 }
        if let track = currentTrack {
            saveLyricsOffset(lyricsOffset, for: track, candidateID: currentSourceCandidateID, manual: true)
        }
    }

    func applyRecommendedLyricsOffset(_ offset: TimeInterval) {
        let clamped = min(max(offset, -12), 12).rounded(toPlaces: 1)
        lyricsOffset = clamped
        if let track = currentTrack {
            saveLyricsOffset(clamped, for: track, candidateID: currentSourceCandidateID, manual: true)
        }
        GlassToastCenter.shared.show(
            icon: "wand.and.stars",
            title: String(format: "歌词时间轴已对齐 (%+.1fs)", clamped)
        )
    }

    /// When AVAsset reveals a real audio duration that conflicts with the initially matched lyrics,
    /// silently re-query multi-source providers with the real duration and hot-swap only if strictly better.
    private func scheduleRealDurationLyricsAutoRematch(
        track: Track,
        realDuration: TimeInterval,
        generation: Int
    ) {
        let currentSnapshot = LyricsService.Result(
            lines: lyricLines,
            isSynced: lyricsSynced,
            sourceName: lyricsSourceName,
            hasTranslation: lyricsHasTranslation,
            sourceDuration: lyricsSourceDuration
        )
        let currentScore = LyricsService.qualityScore(
            for: currentSnapshot,
            expectedDuration: realDuration,
            prefersTranslation: !ArtistNormalizer.containsChinese(track.title)
        )
        let refinedTrack = Track(
            id: track.id,
            title: track.title,
            artist: track.artist,
            album: track.album,
            duration: realDuration,
            artworkURL: track.artworkURL
        )
        Task { [weak self] in
            let rematched = await LyricsService.fetch(for: refinedTrack)
            guard !Task.isCancelled, !rematched.lines.isEmpty else { return }
            let newReport = LyricSyncDetector.analyze(
                lines: rematched.lines,
                audioDuration: realDuration,
                lyricSourceDuration: rematched.sourceDuration
            )
            let newScore = LyricsService.qualityScore(
                for: rematched,
                expectedDuration: realDuration,
                prefersTranslation: !ArtistNormalizer.containsChinese(track.title)
            )
            let resolvesSuspicion = !newReport.isSuspicious
            guard resolvesSuspicion || newScore >= currentScore + 8.0 else { return }
            await MainActor.run {
                guard let self,
                      self.loadGeneration == generation,
                      self.currentTrack?.id == track.id,
                      !self.hasManuallySelectedLyrics else { return }
                self.lyricLines = rematched.lines
                self.lyricsSynced = rematched.isSynced
                self.lyricsSourceName = rematched.sourceName
                self.lyricsHasTranslation = rematched.hasTranslation
                self.lyricsSourceDuration = rematched.sourceDuration
                self.lyricsSyncReport = newReport
            }
            await AppLogger.shared.log(
                .lyrics,
                "Auto-adjusted lyrics for '\(track.title)' to [\(rematched.sourceName)] using real duration \(Int(realDuration))s (score \(Int(currentScore)) -> \(Int(newScore)))"
            )
        }
    }

    private func lyricsOffsetStorageKey(for track: Track, candidateID: String?) -> String {
        if let cid = candidateID?.trimmingCharacters(in: .whitespacesAndNewlines), !cid.isEmpty {
            return "\(track.id)|\(cid)"
        }
        return track.id
    }

    private func storedLyricsOffset(for track: Track, candidateID: String? = nil) -> Double? {
        let dict = UserDefaults.standard.dictionary(forKey: Self.lyricsOffsetStoreKey) as? [String: Double]
        if let cid = candidateID?.trimmingCharacters(in: .whitespacesAndNewlines), !cid.isEmpty,
           let perSource = dict?["\(track.id)|\(cid)"] {
            return perSource
        }
        return dict?[track.id]
    }

    private func saveLyricsOffset(_ value: Double, for track: Track, candidateID: String? = nil, manual: Bool) {
        var dict = (UserDefaults.standard.dictionary(forKey: Self.lyricsOffsetStoreKey) as? [String: Double]) ?? [:]
        let key = lyricsOffsetStorageKey(for: track, candidateID: candidateID)
        if value == 0 && manual {
            dict.removeValue(forKey: key)
        } else {
            dict[key] = value
        }
        if dict.count > 800 { dict = Dictionary(uniqueKeysWithValues: Array(dict.suffix(500))) }
        UserDefaults.standard.set(dict, forKey: Self.lyricsOffsetStoreKey)
    }

    /// 历史版本曾根据 `assetSeconds - expected`（2~8s）自动将歌词前移，但 YouTube/B 站音源多出的 2~8s
    /// 绝大多数位于片尾静音/淡出而非前奏，会导致整首歌词系统性慢 2~8 秒；现已改为严守原始时间戳，
    /// 仅在用户显式手动微调后按单音源持久化偏移。

    /// 一键屏蔽当前魔改/错歌候选（如升调/加速/翻唱 BV 号）并立即重解析切换至下一个干净音源。
    func reportBadCandidateAndSwitch() async {
        guard let track = currentTrack else { return }
        let resume = max(0, currentTime())
        if let cid = currentSourceCandidateID, !cid.isEmpty {
            BlockedCandidateStore.block(cid)
            await AppLogger.shared.log(.audio, "Blocked bad/remixed candidate '\(cid)' for '\(track.displayTitle)'")
        }
        PinnedSourceStore.unpin(for: track)
        if let src = resolvedSource {
            await BestSourceMemory.shared.invalidate(track: track, source: src)
        }
        await startLoadCurrent(excludingSources: [], resumeAt: resume > 3 ? resume : nil)
    }

    /// 手动切换音源失败时回到切换前可用的音源并从原进度继续，短暂提示后自动消失。
    private func rollbackToPreviousSource(reason: String, generation: Int) {
        guard let snap = rollbackSnapshot else { return }
        rollbackSnapshot = nil
        pendingPinCandidate = nil
        currentSourceCandidateID = snap.candidateID
        currentSourceTitle = snap.title
        currentSourceArtist = snap.artist
        attachAndPlay(resolved: snap.audio, generation: generation, resumeAt: snap.resumeAt, allowAutoFallback: true)
        let message = "已自动恢复原音源。\(reason)"
        resolveError = message
        transientErrorDismissTask?.cancel()
        transientErrorDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, let self, self.resolveError == message else { return }
            self.resolveError = nil
        }
        Task { await AppLogger.shared.log(.player, "Source switch rolled back: \(reason)") }
    }

    func applyLyrics(_ option: LyricsSearchOption) {
        hasManuallySelectedLyrics = true
        lyricLines = option.lines
        lyricsSynced = option.isSynced
        lyricsSourceName = option.sourceName
        lyricsHasTranslation = option.hasTranslation
        lyricsSourceDuration = option.duration
        if let track = currentTrack {
            PreferredLyricsStore.remember(sourceName: option.sourceName, duration: option.duration, for: track.id)
        }
        lyricsSyncReport = LyricSyncDetector.analyze(
            lines: option.lines,
            audioDuration: duration > 0 ? duration : currentTrack?.duration,
            lyricSourceDuration: option.duration
        )
    }

    // MARK: - Loading

    private func loadCurrent(generation: Int, excludingSources: Set<AudioService.ResolvedSource>, resumeAt: TimeInterval? = nil) async {
        guard generation == loadGeneration, !Task.isCancelled, queue.indices.contains(currentIndex) else { return }
        let track = queue[currentIndex]
        currentTrack = track
        savePlaybackSession()
        Task { await AppLogger.shared.log(.player, "Loading track '\(track.displayTitle)' by '\(track.displayArtist)'") }
        resolveError = nil
        resolvedSource = nil
        resolvedProviderDetail = nil
        currentSourceCandidateID = nil
        currentSourceTitle = nil
        currentSourceArtist = nil
        lastResolvedURL = nil
        lastResolvedHeaders = [:]
        assetDuration = 0
        if excludingSources.isEmpty {
            lyricLines = []
            lyricsSynced = false
            lyricsSourceName = ""
            lyricsHasTranslation = false
            lyricsSourceDuration = nil
            lyricsSyncReport = .ok
            hasManuallySelectedLyrics = false
            hasAutoRematchedLyricsForCurrentTrack = false
            lyricsOffset = storedLyricsOffset(for: track) ?? 0
            onTrackStarted?(track)
            if autoPlayEnabled && repeatMode != .one && remainingUpcomingCount == 0 {
                Task { [weak self] in
                    _ = await self?.extendQueueIfNeeded(seed: track)
                }
            }
        }
        isResolving = true
        cancelAuxiliaryTasks()
        detachCurrentPlayerItem()

        if excludingSources.isEmpty {
            lyricsTask = Task { [weak self] in
                let lyrics = await LyricsService.fetch(for: track)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.loadGeneration == generation, self.currentTrack?.id == track.id else { return }
                    self.lyricLines = lyrics.lines
                    self.lyricsSynced = lyrics.isSynced
                    self.lyricsSourceName = lyrics.sourceName
                    self.lyricsHasTranslation = lyrics.hasTranslation
                    self.lyricsSourceDuration = lyrics.sourceDuration
                    self.lyricsSyncReport = LyricSyncDetector.analyze(
                        lines: lyrics.lines,
                        audioDuration: self.duration > 0 ? self.duration : track.duration,
                        lyricSourceDuration: lyrics.sourceDuration
                    )
                }
            }
            artworkTask = Task { [weak self] in
                var bestURL = ArtworkURLUpgrader.upgrade(track.artworkURL)
                if ArtworkURLUpgrader.needsSquareArtworkBackfill(bestURL),
                   let backfilled = await ArtworkImageCache.shared.backfillArtworkURL(
                       title: track.title,
                       artist: track.artist
                   ) {
                    bestURL = backfilled
                }
                guard !Task.isCancelled else { return }
                var loadedImg: UIImage?
                if let bestURL {
                    loadedImg = await ArtworkImageCache.shared.image(for: bestURL)
                }
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.loadGeneration == generation, self.currentTrack?.id == track.id else { return }
                    if let bestURL, bestURL != self.currentTrack?.artworkURL {
                        self.currentTrack?.artworkURL = bestURL
                        if self.queue.indices.contains(self.currentIndex),
                           self.queue[self.currentIndex].id == track.id {
                            self.queue[self.currentIndex].artworkURL = bestURL
                        }
                    }
                    if let loadedImg {
                        self.nowPlayingArtworkTrackID = track.id
                        self.nowPlayingArtwork = Self.makeNowPlayingArtwork(for: loadedImg)
                        self.nowPlayingAnimatedArtwork = nil
                        self.updateNowPlaying()

                        // Synthesize iOS 26 3:4 Lock Screen full-screen animated poster in background (cancellable):
                        // prefer real Apple Music / NetEase motion cover MP4 cropped to 3:4, else HD 720x960 Ken Burns.
                        self.posterTask?.cancel()
                        let trackTitle = track.displayTitle
                        let trackArtist = track.displayArtist
                        let trackAlbum = track.album
                        self.posterTask = Task { [weak self] in
                            // Small delay so rapid skipping never spawns heavy video poster encodes.
                            try? await Task.sleep(nanoseconds: 900_000_000)
                            guard !Task.isCancelled else { return }
                            let assets: LockScreenArtworkEngine.PosterAssets?
                            if let motionURL = await MotionCoverService.shared.resolveMotionCoverURL(
                                title: trackTitle,
                                artist: trackArtist,
                                album: trackAlbum
                            ) {
                                assets = await LockScreenArtworkEngine.shared.preparePosterFromMotionVideo(
                                    trackID: track.id,
                                    motionVideoURL: motionURL,
                                    fallbackImage: loadedImg
                                )
                            } else {
                                assets = await LockScreenArtworkEngine.shared.preparePoster(
                                    trackID: track.id,
                                    sourceImage: loadedImg
                                )
                            }
                            guard let assets, !Task.isCancelled else { return }
                            await MainActor.run {
                                guard let self, self.loadGeneration == generation, self.currentTrack?.id == track.id,
                                      let animated = LockScreenArtworkEngine.makeAnimatedArtwork(from: assets) else { return }
                                self.nowPlayingAnimatedArtwork = animated
                                self.updateNowPlaying()
                            }
                        }
                    }
                }
            }
        }

        // Fast path: if the next track was already pre-resolved & pre-buffered in the background,
        // OR if a background prewarm for this exact track is already in-flight, coalesce onto it
        // instead of firing a duplicate audio search + stream resolve!
        if excludingSources.isEmpty {
            var readyPrewarm: PrewarmedTrack?
            if let prewarmed = prewarmedNext,
               prewarmed.trackID == track.id,
               Date().timeIntervalSince(prewarmed.createdAt) < 15 * 60 {
                prewarmedNext = nil
                readyPrewarm = prewarmed
            } else if prewarmTargetTrackID == track.id, let inFlight = prewarmTask {
                prewarmTask = nil
                prewarmTargetTrackID = nil
                await AppLogger.shared.log(.player, "Coalescing in-flight pre-buffer for '\(track.displayTitle)'")
                let awaited = await inFlight.value
                guard generation == loadGeneration, !Task.isCancelled else {
                    awaited?.loader?.cancelAll()
                    return
                }
                if let awaited, awaited.trackID == track.id {
                    if prewarmedNext?.trackID == track.id {
                        prewarmedNext = nil
                    }
                    readyPrewarm = awaited
                }
            }

            if let prewarmed = readyPrewarm {
                let age = Date().timeIntervalSince(prewarmed.createdAt)
                let reuseItem = Self.shouldReusePrewarmedPlayerItem(source: prewarmed.resolved.source, age: age)
                if reuseItem {
                    await AppLogger.shared.log(
                        .player,
                        "Instant pre-buffered hit for '\(track.displayTitle)' (\(prewarmed.resolved.source.label))"
                    )
                    attachAndPlay(
                        resolved: prewarmed.resolved,
                        generation: generation,
                        resumeAt: resumeAt,
                        allowAutoFallback: true,
                        prewarmedItem: prewarmed.item,
                        prewarmedLoader: prewarmed.loader
                    )
                    return
                } else if prewarmed.resolved.source == .youtube {
                    await AppLogger.shared.log(
                        .player,
                        "Pre-warmed YouTube URL stale for '\(track.displayTitle)' (age=\(Int(age))s) — refreshing stream with matched videoID"
                    )
                    if let refreshed = await AudioService.refreshYouTubeStream(for: prewarmed.resolved) {
                        guard generation == loadGeneration, !Task.isCancelled else { return }
                        attachAndPlay(
                            resolved: refreshed,
                            generation: generation,
                            resumeAt: resumeAt,
                            allowAutoFallback: true
                        )
                        return
                    }
                    guard generation == loadGeneration, !Task.isCancelled else { return }
                } else {
                    await AppLogger.shared.log(
                        .player,
                        "Instant pre-resolved hit for '\(track.displayTitle)' (\(prewarmed.resolved.source.label), age=\(Int(age))s -> fresh connection)"
                    )
                    attachAndPlay(
                        resolved: prewarmed.resolved,
                        generation: generation,
                        resumeAt: resumeAt,
                        allowAutoFallback: true
                    )
                    return
                }
            }
        }

        let resolved: ResolvedAudio?
        if excludingSources.isEmpty, let local = DownloadManager.localFileURL(for: track) {
            resolved = ResolvedAudio(url: local, source: .local, format: .aacMP4, providerDetail: "local-cache", headers: [:])
        } else {
            resolved = await AudioService.resolve(
                track,
                excludingSources: excludingSources,
                excludingExtensionChannels: failedExtensionChannelsForTrack
            )
        }
        guard generation == loadGeneration, !Task.isCancelled else { return }

        guard let resolved else {
            isResolving = false
            isPlaying = false
            PinnedSourceStore.unpin(for: track)
            let hasExt = await GlassExtensionAudioRegistry.shared.hasActiveAudioExtensions()
            if !hasExt && !CustomResolverConfig.isConfigured {
                guard generation == loadGeneration else { return }
                resolveError = "尚未安装播放音源扩展，请前往「扩展中心」安装后再播放。"
                return
            }
            let snap = await AudioDiagnosticsStore.shared.snapshot()
            guard generation == loadGeneration else { return }
            if let detail = snap.lastResolveError, !detail.isEmpty {
                resolveError = "无法播放“\(track.displayTitle)”：\(detail)"
            } else {
                resolveError = "无法播放“\(track.displayTitle)”——已安装的音源扩展均未能解析出有效音频流。"
            }
            scheduleAutoSkipIfPossible(generation: generation, failedTitle: track.displayTitle)
            return
        }
        attachAndPlay(
            resolved: resolved,
            generation: generation,
            resumeAt: resumeAt,
            allowAutoFallback: true
        )
    }

    enum TransientRetryAction: Equatable {
        case reuseURLFreshConnection
        case reResolveFreshStream

        var logLabel: String {
            switch self {
            case .reuseURLFreshConnection: return "fresh-conn"
            case .reResolveFreshStream: return "re-resolve"
            }
        }
    }

    /// Pure decision helper: determines how to retry a transient playback failure (`-1005`, etc.).
    /// Pre-warmed items only need a fresh connection on the same URL, whereas a brand-new YouTube
    /// hot link failing immediately indicates a dead/reset CDN edge host and should re-resolve a new URL.
    nonisolated static func transientRetryAction(
        source: AudioService.ResolvedSource,
        wasPrewarmed: Bool
    ) -> TransientRetryAction {
        if source == .youtube && !wasPrewarmed {
            return .reResolveFreshStream
        }
        return .reuseURLFreshConnection
    }

    /// Pure decision helper: whether an already-created pre-warmed `AVPlayerItem` should be reused directly.
    /// YouTube `googlevideo.com` CDN sockets routinely close after ~60-90s of idle pre-buffering (causing `-1005`),
    /// so stale YouTube pre-warmed items should keep their resolved URL (zero re-resolve latency) while opening a fresh socket.
    nonisolated static func shouldReusePrewarmedPlayerItem(
        source: AudioService.ResolvedSource,
        age: TimeInterval
    ) -> Bool {
        guard age >= 0, age < 15 * 60 else { return false }
        if source == .youtube {
            return age < 60
        }
        return true
    }

    private func upcomingNextTrack() -> Track? {
        guard !queue.isEmpty else { return nil }
        if repeatMode == .one { return nil }
        if shuffleEnabled, shuffleOrder.count == queue.count {
            let nextCursor = shuffleCursor + 1
            if nextCursor < shuffleOrder.count {
                let idx = shuffleOrder[nextCursor]
                return queue.indices.contains(idx) ? queue[idx] : nil
            }
            if repeatMode == .all, let firstIdx = shuffleOrder.first, queue.indices.contains(firstIdx) {
                return queue[firstIdx]
            }
            return nil
        }
        let nextIdx = currentIndex + 1
        if queue.indices.contains(nextIdx) {
            return queue[nextIdx]
        }
        if repeatMode == .all, queue.count > 1 {
            return queue.first
        }
        return nil
    }

    /// 当前歌曲稳定起播后，提前在后台解析下一首音源并预热 AVURLAsset/AVPlayerItem（TLS + 元数据预载）。
    private func scheduleNextTrackPrewarm() {
        guard let nextTrack = upcomingNextTrack() else { return }
        if let existing = prewarmedNext,
           existing.trackID == nextTrack.id,
           Date().timeIntervalSince(existing.createdAt) < 15 * 60 {
            return
        }
        if prewarmTargetTrackID == nextTrack.id, prewarmTask != nil {
            return
        }
        prewarmTask?.cancel()
        prewarmTask = nil
        prewarmTargetTrackID = nextTrack.id
        let targetTrack = nextTrack
        let generationAtStart = loadGeneration
        prewarmTask = Task<PrewarmedTrack?, Never> { @MainActor [weak self] in
            // 错峰 1.5s，避免与当前歌曲首包争抢带宽
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return nil }

            if let art = targetTrack.artworkURL {
                ArtworkImageCache.shared.prefetch([art])
            }
            let resolved: ResolvedAudio?
            if let local = DownloadManager.localFileURL(for: targetTrack) {
                resolved = ResolvedAudio(url: local, source: .local, format: .aacMP4, providerDetail: "local-cache", headers: [:])
            } else {
                resolved = await AudioService.resolve(targetTrack, isPrewarm: true)
            }
            guard !Task.isCancelled, let resolved else {
                if self?.prewarmTargetTrackID == targetTrack.id {
                    self?.prewarmTargetTrackID = nil
                    self?.prewarmTask = nil
                }
                return nil
            }

            // 预建 AVURLAsset 并触发 async load(.isPlayable, .duration) 提前完成握手与音轨头解析
            let asset: AVURLAsset
            var loader: (any AudioStreamAssetLoader)?
            let needsDashProxy = resolved.providerDetail.hasPrefix("bili-dash:")
                || resolved.url.pathExtension.lowercased() == "m4s"
            let needsYouTubeProxy = YouTubeStreamAssetLoader.shouldProxy(resolved)
            if needsDashProxy, let proxied = BilibiliDashAssetLoader.makeAsset(for: resolved.url, headers: resolved.headers) {
                loader = proxied.loader
                asset = proxied.asset
            } else if needsYouTubeProxy, let proxied = YouTubeStreamAssetLoader.makeAsset(for: resolved.url, headers: resolved.headers) {
                loader = proxied.loader
                asset = proxied.asset
            } else {
                asset = resolved.headers.isEmpty
                    ? AVURLAsset(url: resolved.url)
                    : AVURLAsset(url: resolved.url, options: ["AVURLAssetHTTPHeaderFieldsKey": resolved.headers])
            }
            let prewarmPlayable: Bool
            do {
                let (playable, _) = try await asset.load(.isPlayable, .duration)
                prewarmPlayable = playable
            } catch {
                loader?.cancelAll()
                await AppLogger.shared.log(.player, "Pre-buffer skipped for '\(targetTrack.displayTitle)' (\(resolved.source.label)): \(error.localizedDescription)")
                if self?.prewarmTargetTrackID == targetTrack.id {
                    self?.prewarmTargetTrackID = nil
                    self?.prewarmTask = nil
                }
                return nil
            }
            guard prewarmPlayable, !Task.isCancelled else {
                loader?.cancelAll()
                if self?.prewarmTargetTrackID == targetTrack.id {
                    self?.prewarmTargetTrackID = nil
                    self?.prewarmTask = nil
                }
                return nil
            }

            let prewarmedItem = AVPlayerItem(asset: asset)
            prewarmedItem.preferredForwardBufferDuration = 12.0
            let built = PrewarmedTrack(
                trackID: targetTrack.id,
                resolved: resolved,
                item: prewarmedItem,
                loader: loader,
                createdAt: Date()
            )
            if let self {
                if self.prewarmTargetTrackID == targetTrack.id {
                    self.prewarmTargetTrackID = nil
                    self.prewarmTask = nil
                }
                if self.loadGeneration == generationAtStart,
                   self.upcomingNextTrack()?.id == targetTrack.id {
                    self.prewarmedNext = built
                    await AppLogger.shared.log(.player, "Pre-buffered next track '\(targetTrack.displayTitle)' via \(resolved.source.label)")
                }
            }
            return built
        }
    }

    private func handleMidStreamStallSignal(
        generation: Int,
        source: AudioService.ResolvedSource,
        allowAutoFallback: Bool
    ) async {
        guard generation == loadGeneration, allowAutoFallback else { return }
        stablePlaybackResetTask?.cancel()
        let outcome = stallDetector.recordStallEvent()
        switch outcome {
        case .ignoredInGracePeriod:
            return
        case .recorded(let count, let threshold):
            await AppLogger.shared.log(.player, "播中缓冲卡顿（\(source.label)）：\(count)/\(threshold)")
            midStreamStallTask?.cancel()
            let timeout = stallDetector.configuration.singleStallTimeout
            midStreamStallTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !Task.isCancelled, let self,
                      self.loadGeneration == generation,
                      self.isPlaying,
                      self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
                if case .shouldFallback(let reason) = self.stallDetector.recordSustainedStallTimeout() {
                    let resumePos = self.currentTime() > 1 ? self.currentTime() : nil
                    await self.handleItemFailed(
                        generation: generation,
                        source: source,
                        reason: reason,
                        allowAutoFallback: allowAutoFallback,
                        resumeAt: resumePos
                    )
                }
            }
        case .shouldFallback(let reason):
            midStreamStallTask?.cancel()
            midStreamStallTask = nil
            let resumePos = currentTime() > 1 ? currentTime() : nil
            await handleItemFailed(
                generation: generation,
                source: source,
                reason: reason,
                allowAutoFallback: allowAutoFallback,
                resumeAt: resumePos
            )
        }
    }

    private func handleItemFailed(
        generation: Int,
        source: AudioService.ResolvedSource,
        reason: String,
        allowAutoFallback: Bool = true,
        resumeAt: TimeInterval? = nil
    ) async {
        guard generation == loadGeneration else { return }
        playbackWatchdogTask?.cancel()
        midStreamStallTask?.cancel()
        midStreamStallTask = nil
        stablePlaybackResetTask?.cancel()
        if rollbackSnapshot != nil {
            rollbackToPreviousSource(reason: "新音源无法播放（\(source.label)）：\(reason)", generation: generation)
            return
        }
        pendingPinCandidate = nil
        if let track = currentTrack, PinnedSourceStore.pinned(for: track)?.sourceRaw == source.rawValue {
            PinnedSourceStore.unpin(for: track)
        }
        await AppLogger.shared.log(.player, "Playback failed (\(source.label)): \(reason)")
        await AudioDiagnosticsStore.shared.recordFailure(provider: "AVPlayer(\(source.label))", reason: reason)
        if source == .youtube {
            if let detail = resolvedProviderDetail, detail.contains("yt-pure:") {
                await AudioService.recordPureAudioPlaybackFailure(reason: reason)
            }
            NetworkRegionStore.shared.triggerOverseasRecheckIfNeeded(reason: reason)
            if YouTubeStreamCircuitBreaker.shared.recordFailure() {
                let cooldown = Int(YouTubeStreamCircuitBreaker.shared.currentCooldownSeconds)
                await AppLogger.shared.log(.audio, "YouTube stream circuit breaker tripped (consecutive failures >= \(YouTubeStreamCircuitBreaker.failureThreshold)) — demoting YouTube behind Bilibili for \(cooldown)s")
            }
        }
        if allowAutoFallback && source == .local {
            if let track = currentTrack {
                await AppLogger.shared.log(.player, "Local cache failed for '\(track.displayTitle)', falling back to online resolver")
            }
            failedSourcesForTrack.insert(.local)
            await startLoadCurrent(excludingSources: failedSourcesForTrack, resumeAt: resumeAt)
            return
        }
        if allowAutoFallback && source == .audioExtension {
            let detailLower = (resolvedProviderDetail ?? "").lowercased()
            let failedChannel: String? = {
                if detailLower.contains("bilibili") { return "bilibili" }
                if detailLower.contains("youtube") { return "youtube" }
                return nil
            }()
            if let ch = failedChannel, !failedExtensionChannelsForTrack.contains(ch) {
                failedExtensionChannelsForTrack.insert(ch)
                await AppLogger.shared.log(.audio, "聚合音源内部通道 \(ch) 播放失败，自动切换下一个内部通道")
                await startLoadCurrent(
                    excludingSources: failedSourcesForTrack,
                    resumeAt: resumeAt,
                    preserveExcludedExtensionChannels: true
                )
                return
            }
        }
        if allowAutoFallback && source != .demo && !failedSourcesForTrack.contains(source) {
            failedSourcesForTrack.insert(source)
            await startLoadCurrent(excludingSources: failedSourcesForTrack, resumeAt: resumeAt)
            return
        }
        isPlaying = false
        isResolving = false
        resolveError = "播放失败（\(source.label)）：\(reason)"
        updateNowPlaying()
        if allowAutoFallback, let track = currentTrack {
            scheduleAutoSkipIfPossible(generation: generation, failedTitle: track.displayTitle)
        }
    }

    private func setupAudioSessionObservers() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor [weak self] in
                guard let self else { return }
                if type == .began {
                    self.volumeFadeTask?.cancel()
                    self.volumeFadeTask = nil
                    self.midStreamStallTask?.cancel()
                    self.midStreamStallTask = nil
                    self.player.pause()
                    self.isPlaying = false
                    self.updateNowPlaying()
                } else if type == .ended,
                          AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume),
                          self.player.currentItem != nil {
                    self.activateAudioSession()
                    self.stallDetector.noteSeek()
                    self.player.play()
                    self.isPlaying = true
                    self.updateNowPlaying()
                }
            }
        }
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isPlaying else { return }
                self.volumeFadeTask?.cancel()
                self.volumeFadeTask = nil
                self.midStreamStallTask?.cancel()
                self.midStreamStallTask = nil
                self.player.pause()
                self.isPlaying = false
                self.savePlaybackSession()
                self.updateNowPlaying()
            }
        }
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.savePlaybackSession()
            }
        }
    }

    private func handleFinished(
        generation: Int,
        source: AudioService.ResolvedSource,
        allowAutoFallback: Bool
    ) async {
        guard generation == loadGeneration else { return }
        let played = currentTime()
        let expected = currentTrack?.duration ?? 0
        // If playback ended prematurely (e.g. truncated stream or 30s preview clip) and user didn't seek to the end,
        // fall back to another audio source instead of unexpectedly skipping to the next song.
        if allowAutoFallback,
           !userDidSeekNearEnd,
           source != .local && source != .demo,
           expected >= 75,
           played < expected * 0.55,
           played < 55,
           !failedSourcesForTrack.contains(source) {
            await handleItemFailed(
                generation: generation,
                source: source,
                reason: "音频流在 \(Int(played)) 秒处异常中断，自动切换其他音源",
                allowAutoFallback: true
            )
            return
        }

        switch repeatMode {
        case .one:
            userDidSeekNearEnd = false
            seek(to: 0)
            player.play()
            isPlaying = true
            updateNowPlaying()
        case .all:
            next()
        case .off:
            if shuffleEnabled {
                if shuffleOrder.count == queue.count, shuffleCursor + 1 < shuffleOrder.count {
                    next()
                } else if autoPlayEnabled {
                    let added = await extendQueueIfNeeded(seed: currentTrack, force: true)
                    if added > 0 || remainingUpcomingCount > 0 {
                        advanceQueueIndex()
                        await startLoadCurrent()
                    } else {
                        isPlaying = false
                    }
                } else {
                    isPlaying = false
                }
            } else if currentIndex + 1 < queue.count {
                next()
            } else if autoPlayEnabled {
                let added = await extendQueueIfNeeded(seed: currentTrack, force: true)
                if added > 0 || remainingUpcomingCount > 0 {
                    advanceQueueIndex()
                    await startLoadCurrent()
                } else {
                    isPlaying = false
                }
            } else {
                isPlaying = false
            }
        }
        updateNowPlaying()
    }

    // MARK: - Now Playing / remote commands

    /// Must be `nonisolated` so Swift 6 does NOT inject a MainActor executor check into
    /// `MPMediaItemArtwork`'s requestHandler closure (MediaRemote invokes it on a background XPC queue).
    nonisolated private static func makeNowPlayingArtwork(for image: UIImage) -> MPMediaItemArtwork {
        let size = image.size.width > 0 && image.size.height > 0
            ? image.size
            : CGSize(width: 600, height: 600)
        return MPMediaItemArtwork(boundsSize: size) { _ in image }
    }

    /// Stable non-zero 64-bit FNV-1a hash for `MPMediaItemPropertyPersistentID`.
    nonisolated static func stablePersistentID(for trackID: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in trackID.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return hash == 0 ? 1 : hash
    }

    /// Builds a clean `MPNowPlayingInfoCenter` payload conforming to Apple's MediaRemote & Music Haptics specs.
    /// Sets `MPNowPlayingInfoPropertyIsLiveStream = false`, stable `MPMediaItemPropertyPersistentID`,
    /// `MPNowPlayingInfoPropertyDefaultPlaybackRate = 1.0`, and omits zero/non-finite durations.
    nonisolated static func buildNowPlayingMetadata(
        track: Track,
        duration: TimeInterval,
        elapsed: TimeInterval,
        isPlaying: Bool,
        queueIndex: Int,
        queueCount: Int,
        resolvedISRC: String?,
        effectivePlaybackRate: Double? = nil
    ) -> [String: Any] {
        let rate = effectivePlaybackRate ?? (isPlaying ? 1.0 : 0.0)
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.displayTitle,
            MPMediaItemPropertyArtist: track.displayArtist,
            MPMediaItemPropertyAlbumTitle: track.album,
            MPMediaItemPropertyPersistentID: NSNumber(value: stablePersistentID(for: track.id)),
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackRate: rate,
            MPNowPlayingInfoPropertyIsLiveStream: false,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: queueIndex,
            MPNowPlayingInfoPropertyPlaybackQueueCount: queueCount,
            MPNowPlayingInfoPropertyExternalContentIdentifier: track.id,
        ]
        if duration.isFinite && duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if elapsed.isFinite && elapsed >= 0 {
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        }
        if let isrc = MusicHapticsEngine.normalizeISRC(track.isrc ?? resolvedISRC) {
            info[MPNowPlayingInfoPropertyInternationalStandardRecordingCode] = isrc
        }
        return info
    }

    /// Flushes and republishes `MPNowPlayingInfoCenter` so iOS `mediaremoted` / `MAMusicHapticsManager`
    /// immediately re-evaluates the playing ISRC and timeline after Music Haptics is toggled ON mid-song.
    func forceResyncNowPlayingForHaptics() {
        guard currentTrack != nil else { return }
        activateAudioSession()
        lastNowPlayingLogKey = ""
        updateNowPlaying(forceFlush: true)
    }

    func updateNowPlaying(forceFlush: Bool = false) {
        var info: [String: Any] = [:]
        var resolvedISRC: String?
        let isAudiblyPlaying = isPlaying && player.timeControlStatus == .playing
        let effectiveRate: Double = isAudiblyPlaying ? 1.0 : 0.0
        if let track = currentTrack {
            resolvedISRC = MusicHapticsEngine.normalizeISRC(track.isrc ?? resolvedISRCByTrackID[track.id])
            info = Self.buildNowPlayingMetadata(
                track: track,
                duration: duration,
                elapsed: currentTime(),
                isPlaying: isPlaying,
                queueIndex: currentIndex,
                queueCount: queue.count,
                resolvedISRC: resolvedISRC,
                effectivePlaybackRate: effectiveRate
            )
            if nowPlayingArtworkTrackID == track.id {
                if let art = nowPlayingArtwork {
                    info[MPMediaItemPropertyArtwork] = art
                }
                if let animated = nowPlayingAnimatedArtwork {
                    info[MPNowPlayingInfoProperty3x4AnimatedArtwork] = animated
                }
            }
        }
        let center = nowPlayingSession.nowPlayingInfoCenter
        // If ISRC arrived asynchronously for an already-published track, briefly clear nowPlayingInfo
        // before publishing the ISRC-enriched dictionary so iOS MediaRemote re-evaluates Music Haptics matching.
        let isrcJustBound = (currentTrack?.id != nil)
            && (currentTrack?.id == lastNowPlayingTrackID)
            && (lastNowPlayingISRC == nil)
            && (resolvedISRC != nil)
        if isrcJustBound || forceFlush {
            center.nowPlayingInfo = nil
        }
        center.nowPlayingInfo = info
        if isAudiblyPlaying {
            nowPlayingSession.becomeActiveIfPossible()
        }
        lastNowPlayingTrackID = currentTrack?.id
        lastNowPlayingISRC = resolvedISRC

        if let track = currentTrack, let isrc = resolvedISRC, isAudiblyPlaying {
            let logKey = "\(track.id)|\(isrc)|\(Int(duration))"
            if logKey != lastNowPlayingLogKey {
                lastNowPlayingLogKey = logKey
                let elapsedSec = Int(currentTime())
                let durSec = Int(duration)
                Task {
                    await AppLogger.shared.log(
                        .player,
                        "NowPlaying synced for Haptics: isrc=\(isrc) rate=1.0 state=playing elapsed=\(elapsedSec)s dur=\(durSec)s"
                    )
                }
            }
        }
    }

    private func handleTrackISRCUpdate(for track: Track?) {
        isrcLookupTask?.cancel()
        isrcLookupTask = nil
        guard let track else {
            MusicHapticsEngine.shared.updateTrack(isrc: nil)
            return
        }
        if let existing = MusicHapticsEngine.normalizeISRC(track.isrc ?? resolvedISRCByTrackID[track.id]) {
            resolvedISRCByTrackID[track.id] = existing
            MusicHapticsEngine.shared.updateTrack(isrc: existing)
            updateNowPlaying()
            return
        }
        MusicHapticsEngine.shared.updateTrack(isrc: nil)
        let trackID = track.id
        let cleanTitle = BilibiliAudioResolver.stripParentheticalSubtitle(ArtistNormalizer.cleanTitleForSearch(track.title))
        let cleanArtist = BilibiliAudioResolver.cleanArtistForFallbackSearch(track.artist)
        let primaryQuery = "\(cleanTitle.isEmpty ? track.title : cleanTitle) \(cleanArtist.isEmpty ? track.artist : cleanArtist)"
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !primaryQuery.isEmpty else { return }
        isrcLookupTask = Task { [weak self] in
            var resolved = await Self.fetchISRCFromDeezer(query: primaryQuery)
            if resolved == nil && !Task.isCancelled {
                resolved = await Self.fetchISRCFromMusicBrainz(
                    title: cleanTitle.isEmpty ? track.title : cleanTitle,
                    artist: cleanArtist.isEmpty ? track.artist : cleanArtist
                )
            }
            guard let isrc = MusicHapticsEngine.normalizeISRC(resolved), !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.resolvedISRCByTrackID[trackID] = isrc
                if self.currentTrack?.id == trackID {
                    MusicHapticsEngine.shared.updateTrack(isrc: isrc)
                    self.updateNowPlaying()
                }
            }
        }
    }

    private nonisolated static func fetchISRCFromDeezer(query: String) async -> String? {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.deezer.com/search?q=\(encoded)&limit=3") else {
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: 4.5)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["data"] as? [[String: Any]] else {
            return nil
        }
        for item in list {
            if let isrc = MusicHapticsEngine.normalizeISRC(item["isrc"] as? String) {
                return isrc
            }
        }
        return nil
    }

    private nonisolated static func fetchISRCFromMusicBrainz(title: String, artist: String) async -> String? {
        let escapedTitle = title.replacingOccurrences(of: "\"", with: "")
        let escapedArtist = artist.replacingOccurrences(of: "\"", with: "")
        let lucene = escapedArtist.isEmpty
            ? "recording:\"\(escapedTitle)\""
            : "recording:\"\(escapedTitle)\" AND artist:\"\(escapedArtist)\""
        var comps = URLComponents(string: "https://musicbrainz.org/ws/2/recording/")
        comps?.queryItems = [
            URLQueryItem(name: "query", value: lucene),
            URLQueryItem(name: "fmt", value: "json"),
            URLQueryItem(name: "limit", value: "5"),
        ]
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 5.0)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("GlassMusic/0.5 (iOS)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let recordings = root["recordings"] as? [[String: Any]] else {
            return nil
        }
        for rec in recordings {
            if let isrcs = rec["isrcs"] as? [String] {
                for code in isrcs {
                    if let valid = MusicHapticsEngine.normalizeISRC(code) {
                        return valid
                    }
                }
            }
        }
        return nil
    }

    private func setupRemoteCommands() {
        let center = nowPlayingSession.remoteCommandCenter
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if self?.isPlaying == false { self?.playPause() }
            }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                if self?.isPlaying == true { self?.playPause() }
            }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let target = posEvent.positionTime
            Task { @MainActor in
                self?.seek(to: target)
            }
            return .success
        }
    }
}

private extension Double {
    func rounded(toPlaces places: Int) -> Double {
        let divisor = pow(10.0, Double(places))
        return (self * divisor).rounded() / divisor
    }
}
