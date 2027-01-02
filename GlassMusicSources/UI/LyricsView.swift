import SwiftUI
import UIKit

// MARK: - 1:1 Apple Music Synced Lyrics View
//
// Features matched to Apple Music iOS 18–26:
// • Continuous dynamic fluid ambient artwork background
// • Compact top bar: 48x48 crisp cover + bold title + translucent artist + glass "..." menu
// • Large bold left-aligned San Francisco lyrics (28pt) with depth-of-field Gaussian blur
// • Active line luminous glow + smooth spring elevation + tap-to-seek with haptic feedback
// • Instrumental interlude breathing dots (● ● ●) during long gaps (>= 6s)
// • User-scroll override: dragging clears all blur immediately & pauses auto-scroll for 3.5s
// • Soft top & bottom gradient fade mask melting lyrics into the backdrop
// • Clean Apple Music bottom transport bar + active Lyrics / AirPlay / Queue bar

struct AppleMusicLyricsContent: View {
    let onCloseLyrics: () -> Void
    let onShowQueue: () -> Void
    var showsQueueButton: Bool = true
    var showsBottomModeBar: Bool = true
    var isLandscapeSplit: Bool = false
    var isCompactLandscape: Bool = false
    var onBottomControlsVisibilityChanged: ((Bool) -> Void)? = nil
    var onCollapsePlayer: (() -> Void)? = nil
    var onHeaderDragChanged: ((CGFloat) -> Void)? = nil
    var onHeaderDragEnded: ((CGFloat, CGFloat) -> Void)? = nil
    var onTapArtist: ((String) -> Void)? = nil

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @AppStorage("GlassMusic.showLyricsTranslation") private var showTranslation = true
    @AppStorage("GlassMusic.lyricsWordGlow") private var enableWordGlow = true
    @AppStorage("GlassMusic.lyricsLargeFont") private var useLargeFont = false

    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showSearchSheet = false
    @State private var isUserScrolling = false
    @State private var scrollResumeTask: Task<Void, Never>?
    @State private var isDraggingProgress = false
    @State private var dragProgress: TimeInterval = 0
    @State private var activeLineIndex: Int?
    @State private var dismissedSyncTrackID: String?
    @State private var isImmersiveFullscreen = false
    @State private var showImmersiveExitPill = false
    @State private var immersiveHintTask: Task<Void, Never>?
    @State private var pinchTriggered = false
    @State private var isTransportAutoHidden = false
    @State private var scrollVisibilityAccumulated: CGFloat = 0
    @State private var lastScrollOffsetY: CGFloat = 0
    @State private var lastVisibilityToggleAt: TimeInterval = 0
    @State private var transportAutoHideTask: Task<Void, Never>?

    private var showsBottomControls: Bool {
        !isLandscapeSplit && !isImmersiveFullscreen && (!isTransportAutoHidden || isDraggingProgress || voiceOverEnabled)
    }

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                if !isImmersiveFullscreen && !isLandscapeSplit {
                    VStack(spacing: 0) {
                        headerBar
                            .padding(.top, 10)
                        if player.lyricsSyncReport.isSuspicious,
                           let reason = player.lyricsSyncReport.reason,
                           dismissedSyncTrackID != player.currentTrack?.id {
                            lyricsSyncWarningBanner(reason: reason)
                        }
                    }
                    .contentShape(Rectangle())
                    .transition(.move(edge: .top).combined(with: .opacity))
                } else if isLandscapeSplit,
                          player.lyricsSyncReport.isSuspicious,
                          let reason = player.lyricsSyncReport.reason,
                          dismissedSyncTrackID != player.currentTrack?.id {
                    lyricsSyncWarningBanner(reason: reason)
                        .padding(.top, 4)
                }
                if player.lyricLines.isEmpty {
                    emptyState
                } else {
                    lyricsScrollBody
                        .simultaneousGesture(
                            TapGesture(count: 1).onEnded {
                                if isTransportAutoHidden && !isImmersiveFullscreen {
                                    revealTransportControls(scheduleAutoHide: true)
                                }
                            }
                        )
                        .simultaneousGesture(
                            TapGesture(count: 2).onEnded {
                                setImmersiveFullscreen(!isImmersiveFullscreen)
                            }
                        )
                        .simultaneousGesture(
                            MagnificationGesture()
                                .onChanged { scale in
                                    guard !pinchTriggered else { return }
                                    if !isImmersiveFullscreen && scale > 1.16 {
                                        pinchTriggered = true
                                        setImmersiveFullscreen(true)
                                    } else if isImmersiveFullscreen && scale < 0.86 {
                                        pinchTriggered = true
                                        setImmersiveFullscreen(false)
                                    }
                                }
                                .onEnded { _ in
                                    pinchTriggered = false
                                }
                        )
                }
                if showsBottomControls {
                    bottomTransportSection
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            if isLandscapeSplit && !isImmersiveFullscreen {
                HStack {
                    Spacer()
                    lyricsOptionsMenuButton
                }
                .padding(.top, 4)
                .padding(.trailing, 4)
                .zIndex(5)
            }

            if isImmersiveFullscreen {
                immersiveTopOverlay
            } else if isTransportAutoHidden && !isDraggingProgress && !voiceOverEnabled {
                VStack {
                    Spacer()
                    Button {
                        revealTransportControls(scheduleAutoHide: true)
                    } label: {
                        Color.clear
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $showSearchSheet) {
            LyricsSearchSheet(initialQuery: defaultQuery)
        }
        .onChange(of: isUserScrolling) { _, scrolling in
            if scrolling && isImmersiveFullscreen {
                flashImmersiveExitPill()
            }
        }
        .onChange(of: player.isPlaying) { _, playing in
            guard !isImmersiveFullscreen else { return }
            if playing {
                scheduleTransportAutoHide()
            } else {
                revealTransportControls(scheduleAutoHide: false)
            }
        }
        .onAppear {
            if player.isPlaying {
                scheduleTransportAutoHide()
            } else {
                revealTransportControls(scheduleAutoHide: false)
            }
            onBottomControlsVisibilityChanged?(showsBottomControls)
        }
        .onChange(of: showsBottomControls) { _, visible in
            onBottomControlsVisibilityChanged?(visible)
        }
        .onDisappear {
            scrollResumeTask?.cancel()
            immersiveHintTask?.cancel()
            transportAutoHideTask?.cancel()
        }
    }

    private func setImmersiveFullscreen(_ enabled: Bool) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.spring(response: 0.38, dampingFraction: 0.86)) {
            isImmersiveFullscreen = enabled
        }
        if enabled {
            flashImmersiveExitPill()
        } else {
            immersiveHintTask?.cancel()
            showImmersiveExitPill = false
        }
    }

    private func flashImmersiveExitPill() {
        immersiveHintTask?.cancel()
        withAnimation(.spring(response: 0.32, dampingFraction: 0.85)) {
            showImmersiveExitPill = true
        }
        immersiveHintTask = Task {
            try? await Task.sleep(for: .seconds(2.6))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.32)) {
                    showImmersiveExitPill = false
                }
            }
        }
    }

    /// Apple Music style borderless fullscreen top zone:
    /// - Swipe down from top edge or tap top edge to reveal/exit fullscreen
    /// - Minimal Liquid Glass exit pill auto-fades out after 2.6s so lyrics stay 100% pure
    private var immersiveTopOverlay: some View {
        VStack(spacing: 8) {
            Color.clear
                .frame(height: 16)

            if showImmersiveExitPill {
                Button {
                    setImmersiveFullscreen(false)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 11, weight: .semibold))
                        Text("退出全屏")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(Color.white.opacity(0.92))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                }
                .glassEffect(.regular.interactive(), in: .capsule)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityLabel("退出全屏歌词")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 16)
        .contentShape(Rectangle())
        .onTapGesture {
            if showImmersiveExitPill {
                setImmersiveFullscreen(false)
            } else {
                flashImmersiveExitPill()
            }
        }
        .highPriorityGesture(
            DragGesture(minimumDistance: 12, coordinateSpace: .local)
                .onEnded { value in
                    if value.translation.height > 36 && abs(value.translation.height) > abs(value.translation.width) {
                        setImmersiveFullscreen(false)
                    }
                }
        )
    }

    private var defaultQuery: String {
        guard let track = player.currentTrack else { return "" }
        return "\(track.title) \(track.artist)".trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Top drag pill & Apple Music compact header

    private var dragHandle: some View {
        Capsule()
            .fill(Color.white.opacity(0.38))
            .frame(width: 38, height: 5)
            .padding(.top, 8)
            .padding(.bottom, 10)
            .contentShape(Rectangle().inset(by: -16))
            .onTapGesture {
                if let onCollapsePlayer {
                    onCollapsePlayer()
                } else {
                    onCloseLyrics()
                }
            }
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            Button(action: onCloseLyrics) {
                ArtworkView(url: player.currentTrack?.artworkURL, size: 50, cornerRadius: 8)
                    .shadow(color: Color.black.opacity(0.35), radius: 8, x: 0, y: 4)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Button(action: onCloseLyrics) {
                    Text(player.currentTrack?.displayTitle ?? "歌词")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                if let artist = player.currentTrack?.displayArtist, !artist.isEmpty {
                    Button {
                        let primary = ArtistNormalizer.primaryArtist(from: artist)
                        onTapArtist?(primary)
                    } label: {
                        Text(artist)
                            .font(.system(size: 15, weight: .regular))
                            .foregroundStyle(Color.white.opacity(0.76))
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer(minLength: 8)

            // Streamlined Apple Music iOS 26 2-button glass pair: Favorite (♡) + More (···).
            // Fullscreen immersive lyrics lives inside the More menu + double-tap / pinch gestures.
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if let track = player.currentTrack {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            let wasLiked = library.isLiked(track)
                            library.toggleLike(track)
                            GlassToastCenter.shared.show(
                                icon: wasLiked ? "heart.slash.fill" : "heart.fill",
                                title: wasLiked ? "已取消喜欢" : "已添加到喜欢",
                                subtitle: track.displayTitle
                            )
                        } label: {
                            Image(systemName: library.isLiked(track) ? "heart.fill" : "heart")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(library.isLiked(track) ? Color.appleMusicPink : Color.white.opacity(0.92))
                                .frame(width: 32, height: 32)
                                .symbolEffect(.bounce, value: library.isLiked(track))
                        }
                        .glassEffect(.regular.interactive(), in: .circle)
                        .accessibilityLabel(library.isLiked(track) ? "取消喜欢" : "喜欢歌曲")
                    }

                    lyricsOptionsMenuButton
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 12)
    }

    private var lyricsOptionsMenuButton: some View {
        Menu {
            if player.lyricsHasTranslation {
                Button {
                    showTranslation.toggle()
                } label: {
                    Label(showTranslation ? "隐藏翻译歌词" : "显示翻译歌词", systemImage: "translate")
                }
            }
            Menu("时间轴微调（当前 \(String(format: "%+.1fs", player.lyricsOffset))）") {
                if let recommended = player.lyricsSyncReport.recommendedAutoOffset {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        player.applyRecommendedLyricsOffset(recommended)
                    } label: {
                        Label(
                            String(format: "智能对齐推荐偏移 (%+.1fs)", recommended),
                            systemImage: "wand.and.stars"
                        )
                    }
                    Divider()
                }
                Button("提前 1.0 秒 (−1.0s)") { player.adjustLyricsOffset(by: -1.0) }
                Button("提前 0.5 秒 (−0.5s)") { player.adjustLyricsOffset(by: -0.5) }
                Button("提前 0.2 秒 (−0.2s)") { player.adjustLyricsOffset(by: -0.2) }
                Button("延后 0.2 秒 (+0.2s)") { player.adjustLyricsOffset(by: 0.2) }
                Button("延后 0.5 秒 (+0.5s)") { player.adjustLyricsOffset(by: 0.5) }
                Button("延后 1.0 秒 (+1.0s)") { player.adjustLyricsOffset(by: 1.0) }
                if player.lyricsOffset != 0 {
                    Divider()
                    Button("重置为 0.0s") { player.adjustLyricsOffset(by: -player.lyricsOffset) }
                }
            }
            Button {
                showSearchSheet = true
            } label: {
                Label("搜索替换歌词", systemImage: "magnifyingglass")
            }
            Divider()
            if !isLandscapeSplit {
                Button {
                    setImmersiveFullscreen(!isImmersiveFullscreen)
                } label: {
                    Label(
                        isImmersiveFullscreen ? "退出全屏歌词" : "全屏沉浸歌词",
                        systemImage: isImmersiveFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
                    )
                }
            }
            Button {
                enableWordGlow.toggle()
            } label: {
                Label(enableWordGlow ? "关闭逐字流光" : "开启逐字流光", systemImage: "sparkles")
            }
            Button {
                useLargeFont.toggle()
            } label: {
                Label(useLargeFont ? "切换标准字号" : "切换大号歌词", systemImage: "textformat.size")
            }
            if !player.lyricLines.isEmpty {
                Button {
                    let text = player.lyricLines.map { line in
                        if showTranslation, let trans = line.translation, !trans.isEmpty {
                            return "\(line.text)\n\(trans)"
                        }
                        return line.text
                    }.joined(separator: "\n")
                    UIPasteboard.general.string = text
                } label: {
                    Label("复制全部歌词", systemImage: "doc.on.doc")
                }
            }
            if !player.lyricsSourceName.isEmpty {
                Label("来源：\(player.lyricsSourceName)", systemImage: "info.circle")
            }
            if !isLandscapeSplit {
                Divider()
                Button(action: onCloseLyrics) {
                    Label("返回专辑封面", systemImage: "photo")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.92))
                .frame(width: 32, height: 32)
        }
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel("更多歌词选项")
    }

    private func lyricsSyncWarningBanner(reason: String) -> some View {
        HStack(spacing: 6) {
            Button {
                showSearchSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "waveform.badge.exclamationmark")
                        .font(.caption2.bold())
                    Text(reason)
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("切换")
                        .font(.caption2.bold())
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let recommended = player.lyricsSyncReport.recommendedAutoOffset {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    player.applyRecommendedLyricsOffset(recommended)
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        dismissedSyncTrackID = player.currentTrack?.id
                    }
                } label: {
                    Text(String(format: "对齐 %+.1fs", recommended))
                        .font(.caption2.bold())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.24), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    dismissedSyncTrackID = player.currentTrack?.id
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .padding(4)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("忽略歌词同步提示")
        }
        .foregroundStyle(Color.orange)
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.14), in: Capsule())
        .padding(.horizontal, isLandscapeSplit ? 10 : 22)
        .padding(.bottom, 8)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    // MARK: - Empty state

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "quote.bubble")
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(Color.white.opacity(0.5))
            Text("暂无同步歌词")
                .font(.title3.bold())
                .foregroundStyle(Color.white.opacity(0.88))
            Text("可以手动搜索 LRCLIB 或网易云双语歌词")
                .font(.subheadline)
                .foregroundStyle(Color.white.opacity(0.55))
            Button {
                showSearchSheet = true
            } label: {
                Label("搜索替换歌词", systemImage: "magnifyingglass")
                    .font(.subheadline.bold())
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Color.white.opacity(0.20), in: Capsule())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 120Hz Smooth Apple Music Synced Lyrics Scroll (Zero ScrollView TimelineView Rebuilds)

    @ViewBuilder
    private var lyricsScrollBody: some View {
        let lines = player.lyricLines

        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 28) {
                    // Top breathing room so first line centers naturally
                    Color.clear.frame(height: 54)

                    // Intro interlude dots before first lyric line (scoped TimelineView only here)
                    if player.lyricsSynced, let first = lines.first, first.time >= 4.0, activeLineIndex == nil {
                        ScopedIntroInterludeView(firstLineTime: first.time, isPaused: !player.isPlaying || isUserScrolling)
                            .id("intro-dots")
                    }

                    ForEach(Array(lines.enumerated()), id: \.element.id) { idx, line in
                        let isCurrent = player.lyricsSynced && (line.index == activeLineIndex)
                        let signedDelta = activeLineIndex.map { line.index - $0 } ?? 0
                        let distance = abs(signedDelta)
                        let isPast = player.lyricsSynced && (signedDelta < 0)
                        let nextTime = (idx + 1 < lines.count) ? lines[idx + 1].time : max(player.duration, line.time + 5)

                        AppleMusicLyricRow(
                            line: line,
                            nextLineTime: nextTime,
                            isCurrent: isCurrent,
                            isSynced: player.lyricsSynced,
                            distance: distance,
                            isPast: isPast,
                            isUserScrolling: isUserScrolling,
                            showTranslation: showTranslation,
                            enableWordGlow: enableWordGlow,
                            useLargeFont: useLargeFont || isImmersiveFullscreen,
                            compactLandscape: isCompactLandscape
                        )
                        .equatable()
                        .id(line.index)
                        .onTapGesture {
                            guard line.time >= 0 else { return }
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            isUserScrolling = false
                            scrollResumeTask?.cancel()
                            activeLineIndex = line.index
                            player.seek(to: max(line.time - player.lyricsOffset, 0))
                            withAnimation(.smooth(duration: 0.42)) {
                                proxy.scrollTo(line.index, anchor: UnitPoint(x: 0.5, y: 0.34))
                            }
                        }

                        // Instrumental gap dots between distant lines (>= 8s gap), scoped to active line only
                        if isCurrent,
                           idx + 1 < lines.count,
                           (nextTime - line.time) >= 8.0 {
                            ScopedGapInterludeView(
                                lineTime: line.time,
                                nextLineTime: nextTime,
                                isPaused: !player.isPlaying || isUserScrolling
                            )
                        }
                    }

                    // Bottom breathing room
                    Color.clear.frame(height: 140)
                }
                .padding(.horizontal, 26)
            }
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top
            } action: { oldOffset, newOffset in
                guard isUserScrolling, !isImmersiveFullscreen, !voiceOverEnabled else {
                    lastScrollOffsetY = newOffset
                    return
                }
                // Ignore rubber-banding near top edge
                if newOffset < 0 && oldOffset < 0 {
                    lastScrollOffsetY = newOffset
                    return
                }
                let delta = newOffset - oldOffset
                lastScrollOffsetY = newOffset
                let now = ProcessInfo.processInfo.systemUptime
                // 0.34s cooldown debounce (Coda 7obu Build 149): filter release jitter & rapid reversal flicker.
                let cooldownElapsed = (now - lastVisibilityToggleAt) >= 0.34
                if delta > 0 {
                    scrollVisibilityAccumulated = max(0, scrollVisibilityAccumulated) + delta
                    if scrollVisibilityAccumulated >= 180, !isTransportAutoHidden, cooldownElapsed {
                        lastVisibilityToggleAt = now
                        hideTransportControls()
                    }
                } else if delta < -2 {
                    scrollVisibilityAccumulated = min(0, scrollVisibilityAccumulated) + delta
                    if scrollVisibilityAccumulated <= -28, isTransportAutoHidden, cooldownElapsed {
                        lastVisibilityToggleAt = now
                        revealTransportControls(scheduleAutoHide: true)
                    }
                }
            }
            .onScrollPhaseChange { _, newPhase in
                switch newPhase {
                case .interacting, .decelerating:
                    scrollResumeTask?.cancel()
                    if !isUserScrolling {
                        isUserScrolling = true
                        scrollVisibilityAccumulated = 0
                    }
                case .idle:
                    if isUserScrolling {
                        scheduleScrollResume()
                    }
                default:
                    break
                }
            }
            // Scroll masks only affect drawing; clip hit-testing so faded offscreen lyric rows
            // never intercept taps on the bottom transport bar (Coda AppleMusicLyricsColumn parity).
            .contentShape(Rectangle())
            .clipped()
            .progressiveVerticalScrollMask(
                topFraction: isLandscapeSplit ? 0.14 : 0.11,
                bottomFraction: isLandscapeSplit ? 0.18 : 0.18
            )
            .onChange(of: activeLineIndex) { _, newValue in
                guard !isUserScrolling, let newValue else { return }
                withAnimation(.spring(response: 0.56, dampingFraction: 0.84, blendDuration: 0.16)) {
                    proxy.scrollTo(newValue, anchor: UnitPoint(x: 0.5, y: isImmersiveFullscreen ? 0.34 : 0.28))
                }
            }
            .onAppear {
                let idx = player.currentLineIndex(lookahead: 0.08)
                activeLineIndex = idx
                if let idx {
                    proxy.scrollTo(idx, anchor: UnitPoint(x: 0.5, y: 0.28))
                }
            }
            .task(id: "\(player.currentTrack?.id ?? "")|\(player.lyricLines.count)|\(player.lyricsOffset)") {
                activeLineIndex = player.currentLineIndex(lookahead: 0.08)
                while !Task.isCancelled {
                    // 30Hz rhythm-tight polling with 80ms visual lookahead so line transitions land on the vocal attack.
                    try? await Task.sleep(for: .milliseconds(33))
                    guard !Task.isCancelled else { break }
                    let idx = player.currentLineIndex(lookahead: 0.08)
                    if idx != activeLineIndex {
                        activeLineIndex = idx
                    }
                }
            }
        }
    }

    private func scheduleScrollResume() {
        scrollResumeTask?.cancel()
        scrollResumeTask = Task {
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeInOut(duration: 0.28)) {
                    isUserScrolling = false
                }
            }
        }
    }

    private func hideTransportControls() {
        guard !voiceOverEnabled, !isDraggingProgress else { return }
        transportAutoHideTask?.cancel()
        scrollVisibilityAccumulated = 0
        if reduceMotion {
            isTransportAutoHidden = true
        } else {
            withAnimation(.easeInOut(duration: 0.24)) {
                isTransportAutoHidden = true
            }
        }
    }

    private func revealTransportControls(scheduleAutoHide: Bool) {
        scrollVisibilityAccumulated = 0
        if reduceMotion {
            isTransportAutoHidden = false
        } else {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                isTransportAutoHidden = false
            }
        }
        if scheduleAutoHide {
            scheduleTransportAutoHide()
        } else {
            transportAutoHideTask?.cancel()
        }
    }

    private func scheduleTransportAutoHide() {
        transportAutoHideTask?.cancel()
        guard !voiceOverEnabled, !isImmersiveFullscreen else { return }
        transportAutoHideTask = Task {
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if player.isPlaying && !isDraggingProgress && !voiceOverEnabled && !isImmersiveFullscreen {
                    hideTransportControls()
                }
            }
        }
    }

    // MARK: - Apple Music Bottom Transport & Mode Bar

    private var displayedTime: TimeInterval {
        isDraggingProgress ? dragProgress : player.currentTime()
    }

    private var bottomTransportSection: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            VStack(spacing: 14) {
                AppleMusicScrubber(
                    currentTime: displayedTime,
                    duration: max(player.duration, 1),
                    isDragging: $isDraggingProgress,
                    dragValue: $dragProgress,
                    onSeek: { player.seek(to: $0) }
                )

                HStack(spacing: 48) {
                    Button { player.previous() } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(Color.white)
                    }
                    Button { player.playPause() } label: {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 38))
                            .foregroundStyle(Color.white)
                            .frame(width: 44, height: 44)
                    }
                    Button { player.next() } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(Color.white)
                    }
                }

                if showsBottomModeBar {
                    HStack {
                        Button(action: onCloseLyrics) {
                            Image(systemName: "quote.bubble.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Color.black.opacity(0.85))
                                .frame(width: 34, height: 28)
                                .background(Color.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        Spacer()
                        AirPlayButtonView()
                            .frame(width: 28, height: 28)
                        Spacer()
                        if showsQueueButton {
                            Button(action: onShowQueue) {
                                Image(systemName: "list.bullet")
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(0.8))
                                    .frame(width: 34, height: 28)
                            }
                        } else {
                            Button {
                                showSearchSheet = true
                            } label: {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundStyle(Color.white.opacity(0.8))
                                    .frame(width: 34, height: 28)
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                } else {
                    // Reserve exact height for FullPlayerContentView's shared persistent bottom bar.
                    Color.clear
                        .frame(height: 28)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, showsBottomModeBar ? 16 : 0)
        }
    }
}

// MARK: - Single Apple Music Lyric Line (Equatable Zero-Jitter + Scoped Active-Line Timeline)

struct AppleMusicLyricRow: View, Equatable {
    let line: LyricLine
    let nextLineTime: TimeInterval
    let isCurrent: Bool
    let isSynced: Bool
    let distance: Int
    var isPast: Bool = false
    let isUserScrolling: Bool
    let showTranslation: Bool
    let enableWordGlow: Bool
    let useLargeFont: Bool
    var compactLandscape: Bool = false

    nonisolated static func == (lhs: AppleMusicLyricRow, rhs: AppleMusicLyricRow) -> Bool {
        lhs.line.id == rhs.line.id
            && lhs.line.text == rhs.line.text
            && lhs.line.translation == rhs.line.translation
            && lhs.line.romanization == rhs.line.romanization
            && lhs.line.backgroundText == rhs.line.backgroundText
            && lhs.line.isDuetRight == rhs.line.isDuetRight
            && lhs.line.words == rhs.line.words
            && abs(lhs.nextLineTime - rhs.nextLineTime) < 0.01
            && lhs.isCurrent == rhs.isCurrent
            && lhs.isSynced == rhs.isSynced
            && min(lhs.distance, 4) == min(rhs.distance, 4)
            && lhs.isPast == rhs.isPast
            && lhs.isUserScrolling == rhs.isUserScrolling
            && lhs.showTranslation == rhs.showTranslation
            && lhs.enableWordGlow == rhs.enableWordGlow
            && lhs.useLargeFont == rhs.useLargeFont
            && lhs.compactLandscape == rhs.compactLandscape
    }

    private var mainFontSize: CGFloat {
        if compactLandscape {
            return useLargeFont ? 27 : 23
        }
        return useLargeFont ? 35 : 30
    }

    private var translationFontSize: CGFloat {
        if compactLandscape {
            return useLargeFont ? 16 : 14
        }
        return useLargeFont ? 21 : 18
    }

    /// Only engages syllable-by-syllable karaoke wiping when true per-word timestamps (AMLL-TTML / YRC / QRC)
    /// exist. Line-only LRC uses clean Apple Music full-line luminous focus instead of robotic equal-speed sweeps.
    nonisolated static func shouldUseWordKaraoke(
        isCurrent: Bool,
        isSynced: Bool,
        enableWordGlow: Bool,
        hasWordTiming: Bool
    ) -> Bool {
        isCurrent && isSynced && enableWordGlow && hasWordTiming
    }

    /// Apple Music staggered wave delay: active line lifts immediately, nearby lines ripple organically.
    nonisolated static func staggeredSpringDelay(distance: Int, isCurrent: Bool, isUserScrolling: Bool) -> Double {
        guard !isCurrent, !isUserScrolling, distance > 0 else { return 0 }
        return Double(min(distance, 4)) * 0.032
    }

    private var targetOpacity: Double {
        guard isSynced else { return 0.92 }
        if isUserScrolling { return isCurrent ? 1.0 : 0.72 }
        if isCurrent { return 1.0 }
        switch distance {
        case 1: return 0.44
        case 2: return 0.28
        default: return 0.18
        }
    }

    /// Apple Music asymmetric depth-of-field Gaussian blur curve:
    /// active line & user-scrolling stay razor sharp (0pt); upcoming lines stay gently legible for look-ahead
    /// with monotonically increasing depth blur, while past lines recede softly further.
    nonisolated static func blurRadius(
        isSynced: Bool,
        isCurrent: Bool,
        isUserScrolling: Bool,
        distance: Int,
        isPast: Bool = false
    ) -> CGFloat {
        guard isSynced, !isCurrent, !isUserScrolling, distance > 0 else { return 0 }
        if isPast {
            switch distance {
            case 1: return 1.8
            case 2: return 3.0
            default: return 4.0
            }
        }
        switch distance {
        case 1: return 0.8
        case 2: return 1.6
        case 3: return 2.4
        default: return 3.2
        }
    }

    private var targetBlurRadius: CGFloat {
        Self.blurRadius(
            isSynced: isSynced,
            isCurrent: isCurrent,
            isUserScrolling: isUserScrolling,
            distance: distance,
            isPast: isPast
        )
    }

    var body: some View {
        let useWordKaraoke = Self.shouldUseWordKaraoke(
            isCurrent: isCurrent,
            isSynced: isSynced,
            enableWordGlow: enableWordGlow,
            hasWordTiming: !line.words.isEmpty
        )
        let waveDelay = Self.staggeredSpringDelay(
            distance: distance,
            isCurrent: isCurrent,
            isUserScrolling: isUserScrolling
        )
        let rowSpring = Animation
            .spring(response: isCurrent ? 0.42 : 0.48, dampingFraction: isCurrent ? 0.80 : 0.86)
            .delay(waveDelay)

        let isRight = line.isDuetRight
        let stackAlignment: HorizontalAlignment = isRight ? .trailing : .leading
        let frameAlignment: Alignment = isRight ? .trailing : .leading
        let textAlignment: TextAlignment = isRight ? .trailing : .leading
        let scaleAnchor: UnitPoint = isRight ? .trailing : .leading

        VStack(alignment: stackAlignment, spacing: 7) {
            Group {
                if useWordKaraoke {
                    ActiveLyricLineText(
                        line: line,
                        nextLineTime: nextLineTime,
                        fontSize: mainFontSize,
                        isUserScrolling: isUserScrolling
                    )
                } else {
                    Text(displayLyric(line.text))
                        .font(.system(size: mainFontSize, weight: .bold, design: .default))
                        .tracking(KaraokeLineCanvasUIView.lyricTracking)
                        .foregroundStyle(Color.white)
                        .lineSpacing(KaraokeLineCanvasUIView.lyricLineSpacing)
                        .shadow(
                            color: (isCurrent && isSynced) ? Color.white.opacity(0.24) : .clear,
                            radius: (isCurrent && isSynced) ? 10 : 0
                        )
                }
            }
            .multilineTextAlignment(textAlignment)
            .frame(maxWidth: .infinity, alignment: frameAlignment)
            .transition(.identity)

            if let bg = line.backgroundText, !bg.isEmpty {
                Text(displayLyric(bg))
                    .font(.system(size: max(16, mainFontSize * 0.62), weight: .semibold, design: .default))
                    .tracking(-0.15)
                    .lineSpacing(2)
                    .multilineTextAlignment(textAlignment)
                    .foregroundStyle(Color.white.opacity(isCurrent ? 0.72 : 0.42))
                    .frame(maxWidth: .infinity, alignment: frameAlignment)
            }

            if showTranslation, let roman = line.romanization, !roman.isEmpty {
                Text(roman)
                    .font(.system(size: max(14, translationFontSize - 2), weight: .medium, design: .default))
                    .tracking(0.1)
                    .lineSpacing(2)
                    .multilineTextAlignment(textAlignment)
                    .foregroundStyle(Color.white.opacity(isCurrent ? 0.74 : 0.44))
                    .frame(maxWidth: .infinity, alignment: frameAlignment)
            }

            if showTranslation, let trans = line.translation, !trans.isEmpty {
                Text(displayLyric(trans))
                    .font(.system(size: translationFontSize, weight: .semibold, design: .default))
                    .tracking(-0.2)
                    .lineSpacing(3)
                    .multilineTextAlignment(textAlignment)
                    .foregroundStyle(Color.white.opacity(isCurrent ? 0.88 : 0.56))
                    .frame(maxWidth: .infinity, alignment: frameAlignment)
            }
        }
        // Frame BEFORE scaleEffect so short lines stay strictly pinned to their alignment edge when scaling up.
        .frame(maxWidth: .infinity, alignment: frameAlignment)
        .scaleEffect(isCurrent ? 1.035 : (isPast && isSynced && !isUserScrolling ? 0.985 : 1.0), anchor: scaleAnchor)
        .offset(y: (isCurrent && isSynced && !isUserScrolling) ? -2 : 0)
        .opacity(isPast && isSynced && !isUserScrolling ? targetOpacity * 0.78 : targetOpacity)
        .blur(radius: targetBlurRadius)
        .contentShape(Rectangle())
        .animation(rowSpring, value: isCurrent)
        .animation(rowSpring, value: distance)
        .animation(.easeOut(duration: 0.16), value: isUserScrolling)
    }

    private func displayLyric(_ text: String) -> String {
        let isJapaneseOrKorean = text.unicodeScalars.contains { scalar in
            (0x3040...0x30FF).contains(scalar.value) || (0xAC00...0xD7AF).contains(scalar.value)
        }
        return isJapaneseOrKorean ? text : TextDisplayConverter.display(text)
    }
}

/// 60fps native CoreText tile + dirty-rect + `drawsAsynchronously` word-by-word karaoke renderer.
/// Completely decoupled from SwiftUI's layout diff cycle to keep 120Hz scrolling and gestures stutter-free.
private struct ActiveLyricLineText: View {
    let line: LyricLine
    let nextLineTime: TimeInterval
    let fontSize: CGFloat
    let isUserScrolling: Bool

    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        KaraokeLineCanvasView(
            line: line,
            nextLineTime: nextLineTime,
            fontSize: fontSize,
            isPlaying: player.isPlaying,
            isUserScrolling: isUserScrolling,
            timeProvider: { [weak player] in
                guard let player else { return 0 }
                return player.currentTime() + player.lyricsOffset
            }
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ScopedIntroInterludeView: View {
    let firstLineTime: TimeInterval
    let isPaused: Bool
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.12, paused: isPaused)) { _ in
            let now = player.currentTime() + player.lyricsOffset
            if now < firstLineTime {
                InterludeDotsView(
                    progress: min(max(now / max(firstLineTime, 0.1), 0), 1),
                    isActive: true
                )
            }
        }
    }
}

private struct ScopedGapInterludeView: View {
    let lineTime: TimeInterval
    let nextLineTime: TimeInterval
    let isPaused: Bool
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.12, paused: isPaused)) { _ in
            let now = player.currentTime() + player.lyricsOffset
            let gapStart = lineTime + 3.2
            if now > gapStart && now < nextLineTime - 0.5 {
                let gapTotal = max(nextLineTime - gapStart, 0.5)
                InterludeDotsView(
                    progress: min(max((now - gapStart) / gapTotal, 0), 1),
                    isActive: true
                )
            }
        }
    }
}

// MARK: - Apple Music Instrumental Interlude Breathing Dots (● ● ●)

private struct InterludeDotsView: View {
    let progress: Double
    let isActive: Bool

    var body: some View {
        HStack(spacing: 10) {
            ForEach(0..<3, id: \.self) { idx in
                let threshold = Double(idx) / 3.0
                let fill = min(max((progress - threshold) * 3.0, 0), 1)
                Circle()
                    .fill(Color.white)
                    .frame(width: 11, height: 11)
                    .scaleEffect(0.72 + 0.38 * fill)
                    .opacity(0.28 + 0.72 * fill)
                    .shadow(color: Color.white.opacity(0.35 * fill), radius: 6)
            }
        }
        .padding(.vertical, 6)
        .animation(.easeInOut(duration: 0.25), value: progress)
    }
}

// MARK: - Apple Music Custom Expanding Capsule Scrubber

struct AppleMusicScrubber: View {
    let currentTime: TimeInterval
    let duration: TimeInterval
    @Binding var isDragging: Bool
    @Binding var dragValue: TimeInterval
    let onSeek: (TimeInterval) -> Void
    var badgeText: String? = nil
    var onBadgeTap: (() -> Void)? = nil

    private var fraction: CGFloat {
        guard duration > 0 else { return 0 }
        return CGFloat(min(max(currentTime / duration, 0), 1))
    }

    private var remainingText: String {
        guard duration > 0 else { return "-0:00" }
        return "-" + max(duration - currentTime, 0).mmss
    }

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let height: CGFloat = isDragging ? 14 : 7
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.24))
                        .frame(height: height)
                    Capsule()
                        .fill(Color.white.opacity(isDragging ? 1.0 : 0.88))
                        .frame(width: max(height, width * fraction), height: height)
                        .shadow(color: isDragging ? Color.white.opacity(0.35) : .clear, radius: 6)
                }
                .frame(maxHeight: .infinity)
                .overlay {
                    HorizontalSliderGestureOverlay(
                        onChanged: { pct in
                            if !isDragging {
                                isDragging = true
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            }
                            dragValue = Double(pct) * duration
                        },
                        onEnded: { pct in
                            let target = Double(pct) * duration
                            dragValue = target
                            isDragging = false
                            onSeek(target)
                        }
                    )
                }
                .animation(.spring(response: 0.28, dampingFraction: 0.72), value: isDragging)
            }
            .frame(height: 28)

            HStack {
                Text(currentTime.mmss)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(isDragging ? 0.98 : 0.65))
                    .scaleEffect(isDragging ? 1.08 : 1.0, anchor: .leading)
                    .offset(y: isDragging ? 3 : 0)
                    .monospacedDigit()
                Spacer()
                if let badgeText, !badgeText.isEmpty {
                    Button {
                        onBadgeTap?()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "waveform")
                                .font(.system(size: 9, weight: .bold))
                            Text(badgeText)
                                .font(.system(size: 10, weight: .bold))
                        }
                        .foregroundStyle(Color.white.opacity(0.92))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.18), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
                Text(remainingText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.white.opacity(isDragging ? 0.98 : 0.65))
                    .scaleEffect(isDragging ? 1.08 : 1.0, anchor: .trailing)
                    .offset(y: isDragging ? 3 : 0)
                    .monospacedDigit()
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.72), value: isDragging)
        }
    }
}

// MARK: - Manual Lyrics Replacement Sheet

private struct LyricsSearchSheet: View {
    let initialQuery: String
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var options: [LyricsSearchOption] = []
    @State private var isSearching = false

    var body: some View {
        NavigationStack {
            List {
                if isSearching {
                    ProgressView("正在搜索歌词…")
                } else if options.isEmpty {
                    Text("输入歌名或艺人搜索替代歌词（网易云 / QQ 音乐 / LRCLIB）")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(options) { item in
                        Button {
                            player.applyLyrics(item)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).font(.headline)
                                HStack {
                                    Text(item.artist).font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(item.sourceName).font(.caption2).foregroundStyle(Color.appleMusicPink)
                                }
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "搜索歌名 / 艺人")
            .onSubmit(of: .search) { Task { await runSearch() } }
            .navigationTitle("替换歌词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .task {
                query = initialQuery
                await runSearch()
            }
        }
    }

    private func runSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        defer { isSearching = false }
        options = await LyricsService.searchOptions(query: trimmed)
    }
}
