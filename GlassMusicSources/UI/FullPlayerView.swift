import AVFoundation
import AVKit
import CoreImage
import MediaPlayer
import SwiftUI
import UIKit

// 全局动态强调色：默认系统黑白风（浅色纯黑 / 深色纯白），用户可在设置中自选强调色。
// 注意：绝不在 .foregroundStyle 里写 .accentColor（那曾导致 CI 崩溃），
// 永远写 Color.appleMusicPink / Color.nowPlayingAccent / Color.contrastOnAccent 这类完整写法。
extension Color {
    static var appleMusicPink: Color { AppAppearanceStore.dynamicAccentColor }
    static var nowPlayingAccent: Color { AppAppearanceStore.dynamicAccentColor }
    static var contrastOnAccent: Color { AppAppearanceStore.dynamicContrastOnAccent }
}

/// 全局极简动态播放指示图标（Apple Music 风格 3 柱圆角均衡器：播放时丝滑律动，暂停时收平静止）。
struct NowPlayingBars: View {
    let isPlaying: Bool
    var color: Color = Color.nowPlayingAccent
    var barWidth: CGFloat = 2.4
    var spacing: CGFloat = 2.0
    var maxHeight: CGFloat = 13.0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let h0 = barHeight(phase: 0.0, speed: 5.4, t: t)
            let h1 = barHeight(phase: 1.7, speed: 6.6, t: t)
            let h2 = barHeight(phase: 3.2, speed: 4.8, t: t)
            Canvas { ctx, size in
                let heights = [h0, h1, h2]
                for (idx, h) in heights.enumerated() {
                    let x = CGFloat(idx) * (barWidth + spacing)
                    let rect = CGRect(x: x, y: size.height - h, width: barWidth, height: h)
                    ctx.fill(Path(roundedRect: rect, cornerRadius: barWidth * 0.5), with: .color(color))
                }
            }
            .frame(width: barWidth * 3 + spacing * 2, height: maxHeight)
        }
        .frame(minWidth: 16, alignment: .center)
        .accessibilityHidden(true)
    }

    private func barHeight(phase: Double, speed: Double, t: TimeInterval) -> CGFloat {
        guard isPlaying else { return max(2.8, maxHeight * 0.24) }
        let wave = (sin(t * speed + phase) + 1.0) * 0.5
        let secondary = (sin(t * (speed * 0.55) + phase * 1.4) + 1.0) * 0.5
        let combined = wave * 0.68 + secondary * 0.32
        return maxHeight * (0.24 + 0.76 * CGFloat(combined))
    }

    private func bar(height: CGFloat) -> some View {
        Capsule(style: .continuous)
            .fill(color)
            .frame(width: barWidth, height: height)
    }
}

/// 一键滚动定位到正在播放的歌曲（紧凑液态玻璃圆钮，仅当该曲目在当前列表内时显示）。
struct LocateNowPlayingButton: View {
    let tracks: [Track]
    let proxy: ScrollViewProxy
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        if let id = player.currentTrack?.id, tracks.contains(where: { $0.id == id }) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.easeInOut(duration: 0.4)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            } label: {
                Image(systemName: "dot.scope")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 34, height: 34)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.8))
                    .shadow(color: .black.opacity(0.16), radius: 6, y: 2)
            }
            .buttonStyle(ScalePressButtonStyle(scale: 0.92))
            .padding(.trailing, 14)
            .padding(.bottom, 98)
            .accessibilityLabel("定位到正在播放")
        }
    }
}

/// 高对比主胶囊按钮：默认浅色模式纯黑底白字、深色模式纯白底黑字；自选强调色时自动适配对比文字。
struct WhitePillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.contrastOnAccent)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                Color.appleMusicPink.opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1.0) : 0.35),
                in: Capsule()
            )
    }
}

// MARK: - Mini player (iOS 26 Native Liquid Glass TabView Bottom Accessory, no progress bar)

struct MiniPlayerView: View {
    let namespace: Namespace.ID
    let onExpand: () -> Void
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    private var isInline: Bool {
        placement == .inline
    }

    var body: some View {
        HStack(spacing: isInline ? 10 : 12) {
            if let track = player.currentTrack {
                Button(action: onExpand) {
                    HStack(spacing: isInline ? 10 : 12) {
                        ArtworkView(
                            url: track.artworkURL,
                            size: isInline ? 30 : 38,
                            cornerRadius: isInline ? 6 : 8
                        )
                        .overlay(alignment: .bottomTrailing) {
                            if !isInline {
                                MiniPlayerCompanionMicroBadge()
                            }
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            MarqueeText(
                                text: track.displayTitle,
                                font: .system(size: isInline ? 14 : 15, weight: .semibold),
                                color: Color.primary,
                                speed: 28,
                                spacing: 36,
                                startDelay: 1.8,
                                fadeWidth: 10
                            )
                            if !isInline {
                                Text(track.displayArtist)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    player.playPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: isInline ? 17 : 20, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)

                if !isInline {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        player.next()
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(Color.primary)
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.secondary.opacity(0.2))
                        .frame(width: isInline ? 30 : 38, height: isInline ? 30 : 38)
                        .overlay {
                            Image(systemName: "music.note")
                                .font(.system(size: isInline ? 13 : 16, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    Text("未在播放")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
        .padding(.horizontal, isInline ? 10 : 14)
        .padding(.vertical, isInline ? 4 : 6)
        .gesture(
            DragGesture(minimumDistance: 16)
                .onEnded { value in
                    guard player.currentTrack != nil else { return }
                    let dx = value.translation.width
                    let dy = value.translation.height
                    if abs(dx) > abs(dy) && abs(dx) > 42 {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        if dx < 0 {
                            player.next()
                        } else {
                            player.previous()
                        }
                    } else if dy < -22 {
                        onExpand()
                    }
                }
        )
    }
}

private struct AppleMusicControlButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.84 : 1.0)
            .opacity(configuration.isPressed ? 0.72 : 1.0)
            .animation(.spring(response: 0.24, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: - Full player (Apple Music iOS 26)

struct FullPlayerView: View {
    let namespace: Namespace.ID
    let onCollapse: () -> Void
    @EnvironmentObject private var player: AudioPlayerManager

    @State private var showLyrics = false
    @State private var isDismissing = false

    /// Pure layout helper: during iOS 18+/26 `.navigationTransition(.zoom(...))` first frame,
    /// `GeometryReader` can transiently report the mini-player's shrunken bounds, crushing the
    /// full player into a tiny clump at the bottom center if used directly. Fall back to the
    /// active window/screen bounds whenever `geometrySize` is collapsed.
    /// Orientation-agnostic so compact iPhone landscape (e.g. 852×393, 932×430) is NEVER misclassified
    /// as collapsed and stretched to 844pt tall.
    nonisolated static func resolvedCanvasSize(
        geometrySize: CGSize,
        fallbackBounds: CGSize
    ) -> CGSize {
        let minShortEdge: CGFloat = 280
        let minLongEdge: CGFloat = 440
        func isValid(_ size: CGSize) -> Bool {
            min(size.width, size.height) >= minShortEdge && max(size.width, size.height) >= minLongEdge
        }
        if isValid(geometrySize) {
            return geometrySize
        }
        if isValid(fallbackBounds) {
            return fallbackBounds
        }
        let w = max(geometrySize.width, fallbackBounds.width)
        let h = max(geometrySize.height, fallbackBounds.height)
        if w > h {
            return CGSize(width: max(w, 844), height: max(h, 390))
        }
        return CGSize(width: max(w, 390), height: max(h, 844))
    }

    struct LandscapeLayoutMetrics: Equatable, Sendable {
        let isCompactHeight: Bool
        let leftColumnWidth: CGFloat
        let artworkSize: CGFloat
        let columnSpacing: CGFloat
        let verticalSpacing: CGFloat
        let showsVolumeRow: Bool
    }

    /// Deterministic landscape layout budget preventing vertical clipping on compact iPhones (height 375–430pt)
    /// while preserving spacious stacked album presentation on iPad (height >= 540pt).
    nonisolated static func landscapeLayoutMetrics(
        for screenSize: CGSize,
        safeTop: CGFloat,
        safeBottom: CGFloat,
        safeLeading: CGFloat,
        safeTrailing: CGFloat
    ) -> LandscapeLayoutMetrics {
        let usableWidth = max(320, screenSize.width - max(safeLeading, 20) - max(safeTrailing, 18))
        let usableHeight = max(280, screenSize.height - max(safeTop, 8) - max(safeBottom, 10))
        let isCompact = screenSize.height < 540
        if isCompact {
            let leftWidth = min(max(usableWidth * 0.44, 290), 390)
            let artSize = min(max(usableHeight * 0.29, 86), 116)
            return LandscapeLayoutMetrics(
                isCompactHeight: true,
                leftColumnWidth: leftWidth,
                artworkSize: artSize,
                columnSpacing: 20,
                verticalSpacing: usableHeight < 365 ? 7 : 10,
                showsVolumeRow: usableHeight >= 335
            )
        } else {
            let leftWidth = min(usableWidth * 0.42, 420)
            let maxArtFromHeight = max(160, usableHeight - 316)
            let artSize = min(leftWidth - 16, min(screenSize.height * 0.44, maxArtFromHeight))
            return LandscapeLayoutMetrics(
                isCompactHeight: false,
                leftColumnWidth: leftWidth,
                artworkSize: max(156, artSize),
                columnSpacing: 28,
                verticalSpacing: 12,
                showsVolumeRow: true
            )
        }
    }

    private static var activeWindowBoundsSize: CGSize {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let window = scenes.flatMap(\.windows).first(where: { $0.isKeyWindow })
            ?? scenes.flatMap(\.windows).first {
            return window.bounds.size
        }
        return UIScreen.main.bounds.size
    }

    var body: some View {
        // Coda-aligned iOS 18+/26 native zoom presentation:
        // The system `.navigationTransition(.zoom(...))` owns interactive drag-to-dismiss,
        // corner radius morphing, and velocity-matched spring return to the mini player.
        // Do NOT overlay custom vertical DragGesture / .offset(y:) / opaque material backdrops.
        GeometryReader { geo in
            let canvasSize = Self.resolvedCanvasSize(
                geometrySize: geo.size,
                fallbackBounds: Self.activeWindowBoundsSize
            )
            FullPlayerContentView(
                namespace: namespace,
                screenSize: canvasSize,
                safeAreaInsets: geo.safeAreaInsets,
                showLyrics: $showLyrics,
                onCollapseSmoothly: {
                    guard !isDismissing else { return }
                    isDismissing = true
                    onCollapse()
                },
                onCollapseAndNavigate: { navigate in
                    collapseAndNavigate(navigate)
                }
            )
            .frame(width: canvasSize.width, height: canvasSize.height)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .center)
        }
        .ignoresSafeArea()
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .onAppear {
            isDismissing = false
        }
        .onDisappear {
            isDismissing = false
        }
    }

    private func collapseAndNavigate(_ navigate: @escaping () -> Void) {
        // Push the destination (album / artist) UNDER the full-screen player first so the user
        // never sees a flash of the Home tab while the native 120Hz zoom transition dismisses.
        var pushTx = Transaction()
        pushTx.disablesAnimations = true
        withTransaction(pushTx) {
            navigate()
        }
        onCollapse()
    }
}

/// 独立隔离的全屏播放器内容层：不接收 `dismissDragOffset`，确保 120Hz 垂直下拉拖动时
/// SwiftUI 零重建内部 2000 行视图树，仅驱动外层 CALayer 平移。
private struct FullPlayerContentView: View {
    let namespace: Namespace.ID
    let screenSize: CGSize
    let safeAreaInsets: EdgeInsets
    @Binding var showLyrics: Bool
    let onCollapseSmoothly: () -> Void
    let onCollapseAndNavigate: (@escaping () -> Void) -> Void

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var router: AppNavigationRouter

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var xiaomanCompanion = XiaomanCompanionStore.shared
    @State private var showQueue = false
    @State private var showAddSheet = false
    @State private var showSourcesSheet = false
    @State private var showCreditsSheet = false
    @State private var showCommentsSheet = false
    @State private var showLyricPosterSheet = false
    @State private var showXiaomanSheet = false
    @State private var lyricsBottomControlsVisible = true
    @State private var heartBurstTrigger = 0

    private func setShowLyrics(_ next: Bool) {
        guard showLyrics != next else { return }
        if !next {
            lyricsBottomControlsVisible = true
        }
        if reduceMotion {
            showLyrics = next
        } else {
            withAnimation(.smooth(duration: 0.26)) {
                showLyrics = next
            }
        }
    }

    private var isLandscapeSplit: Bool {
        screenSize.width > screenSize.height && screenSize.width >= 600
    }

    var body: some View {
        let windowInsets = Self.hardwareSafeAreaInsets
        let safeTop = max(safeAreaInsets.top, windowInsets.top)
        let safeBottom = max(safeAreaInsets.bottom, windowInsets.bottom)
        let bottomInset = max(safeBottom, 16) + 4
        let hideSharedBottomBar = !isLandscapeSplit && showLyrics && !lyricsBottomControlsVisible

        ZStack(alignment: .bottom) {
            AmbientArtworkBackground(
                url: player.currentTrack?.artworkURL,
                isPlaying: player.isPlaying,
                isPausedForGesture: false
            )
            .ignoresSafeArea()

            if isLandscapeSplit {
                let metrics = FullPlayerView.landscapeLayoutMetrics(
                    for: screenSize,
                    safeTop: safeTop,
                    safeBottom: safeBottom,
                    safeLeading: safeAreaInsets.leading,
                    safeTrailing: safeAreaInsets.trailing
                )
                HStack(spacing: metrics.columnSpacing) {
                    if metrics.isCompactHeight {
                        // Compact iPhone landscape: horizontal cover+title header card keeps 100% of artwork,
                        // scrubber, transport controls, volume & queue inside 375–430pt height with zero clipping.
                        VStack(spacing: metrics.verticalSpacing) {
                            HStack {
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    onCollapseSmoothly()
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "chevron.down")
                                            .font(.system(size: 12, weight: .bold))
                                        Text("收起")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .foregroundStyle(Color.white.opacity(0.84))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.white.opacity(0.12), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("收起播放页")

                                Spacer()

                                if xiaomanCompanion.isPlayerBadgeActive {
                                    XiaomanBeatBadge(isPlaying: player.isPlaying, size: 22) {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        showXiaomanSheet = true
                                    }
                                }
                            }

                            HStack(alignment: .center, spacing: 14) {
                                artwork(width: metrics.artworkSize, isCompactLandscape: true)
                                compactLandscapeMetaColumn
                            }

                            PlayerProgressTimelineSection(
                                qualityBadgeText: qualityBadgeText,
                                isPaused: false,
                                onBadgeTap: { showSourcesSheet = true }
                            )

                            if player.isResolving || player.resolveError != nil || downloads.downloadError != nil || downloads.downloadNotice != nil {
                                statusSection
                            }

                            compactLandscapeControlsRow

                            if metrics.showsVolumeRow {
                                volumeRow
                            }

                            landscapeBottomRow
                                .padding(.horizontal, 10)
                        }
                        .frame(width: metrics.leftColumnWidth)
                        .frame(maxHeight: .infinity, alignment: .center)
                        .padding(.leading, max(safeAreaInsets.leading, 20))
                        .padding(.top, max(safeTop, 8))
                        .padding(.bottom, max(safeBottom, 10))
                    } else {
                        // Spacious iPad / regular landscape split layout
                        VStack(spacing: metrics.verticalSpacing) {
                            ZStack {
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    onCollapseSmoothly()
                                } label: {
                                    dragHandle
                                        .padding(.horizontal, 36)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if xiaomanCompanion.isPlayerBadgeActive {
                                    HStack {
                                        Spacer()
                                        XiaomanBeatBadge(isPlaying: player.isPlaying, size: 22) {
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                            showXiaomanSheet = true
                                        }
                                    }
                                }
                            }
                            Spacer(minLength: 2)
                            artwork(width: metrics.artworkSize)
                            Spacer(minLength: 2)
                            titleRow
                            PlayerProgressTimelineSection(
                                qualityBadgeText: qualityBadgeText,
                                isPaused: false,
                                onBadgeTap: { showSourcesSheet = true }
                            )
                            statusSection
                            controlsRow
                            volumeRow
                            landscapeBottomRow
                                .padding(.horizontal, 12)
                        }
                        .frame(width: metrics.leftColumnWidth)
                        .padding(.leading, max(safeAreaInsets.leading, 24))
                        .padding(.top, max(safeTop, 12))
                        .padding(.bottom, max(safeBottom, 14))
                    }

                    AppleMusicLyricsContent(
                        onCloseLyrics: {},
                        onShowQueue: { showQueue = true },
                        showsQueueButton: false,
                        showsBottomModeBar: false,
                        isLandscapeSplit: true,
                        isCompactLandscape: metrics.isCompactHeight,
                        onCollapsePlayer: { onCollapseSmoothly() },
                        onTapArtist: { artistName in
                            onCollapseAndNavigate {
                                router.openArtist(artistName, returnToPlayer: true)
                            }
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.trailing, max(safeAreaInsets.trailing, 18))
                    .padding(.top, max(safeTop, 8))
                    .padding(.bottom, max(safeBottom, 10))
                }
                .frame(width: screenSize.width, height: screenSize.height)
            } else {
                // Keep the main player permanently mounted so rapid repeated lyrics <-> player toggles
                // can never interrupt a SwiftUI removal transition and leave the view stuck at opacity 0 (black screen).
                VStack(spacing: 12) {
                    ZStack {
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            onCollapseSmoothly()
                        } label: {
                            dragHandle
                                .padding(.horizontal, 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if xiaomanCompanion.isPlayerBadgeActive {
                            HStack {
                                Spacer()
                                XiaomanBeatBadge(isPlaying: player.isPlaying, size: 24) {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    showXiaomanSheet = true
                                }
                            }
                        }
                    }
                    Spacer(minLength: 2)
                    artwork(width: min(screenSize.width - 52, screenSize.height * 0.37))
                    Spacer(minLength: 2)
                    titleRow
                    PlayerProgressTimelineSection(
                        qualityBadgeText: qualityBadgeText,
                        isPaused: showLyrics,
                        onBadgeTap: { showSourcesSheet = true }
                    )
                    statusSection
                    controlsRow
                    volumeRow
                    // Reserve exact height for the shared persistent bottom mode bar so layout spacing stays unchanged.
                    Color.clear
                        .frame(height: 28)
                }
                .padding(.horizontal, 26)
                .padding(.top, safeTop + 4)
                .padding(.bottom, bottomInset)
                .frame(width: screenSize.width, height: screenSize.height)
                .scaleEffect(showLyrics ? 0.94 : 1.0, anchor: .top)
                .offset(y: showLyrics ? -24 : 0)
                .opacity(showLyrics ? 0.0 : 1.0)
                .allowsHitTesting(!showLyrics)
                .accessibilityHidden(showLyrics)
                .animation(reduceMotion ? nil : .smooth(duration: 0.30), value: showLyrics)

                if showLyrics {
                    AppleMusicLyricsContent(
                        onCloseLyrics: {
                            setShowLyrics(false)
                        },
                        onShowQueue: { showQueue = true },
                        showsQueueButton: true,
                        showsBottomModeBar: false,
                        onBottomControlsVisibilityChanged: { visible in
                            guard lyricsBottomControlsVisible != visible else { return }
                            if reduceMotion {
                                lyricsBottomControlsVisible = visible
                            } else {
                                withAnimation(.easeInOut(duration: 0.24)) {
                                    lyricsBottomControlsVisible = visible
                                }
                            }
                        },
                        onCollapsePlayer: {
                            onCollapseSmoothly()
                        },
                        onTapArtist: { artistName in
                            onCollapseAndNavigate {
                                router.openArtist(artistName, returnToPlayer: true)
                            }
                        }
                    )
                    .padding(.top, safeTop + 6)
                    .padding(.bottom, bottomInset)
                    .frame(width: screenSize.width, height: screenSize.height)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .asymmetric(
                                insertion: .opacity.combined(with: .offset(y: 22)),
                                removal: .opacity.combined(with: .offset(y: 14))
                            )
                    )
                    .animation(
                        reduceMotion ? nil : .interpolatingSpring(mass: 1, stiffness: 350, damping: 40),
                        value: showLyrics
                    )
                    .zIndex(1)
                }

                // Shared persistent 3-button bottom bar (Lyrics / AirPlay / Queue) anchored identically
                // across cover and lyrics modes so toggling lyrics animates smoothly in place.
                bottomRow
                    .padding(.horizontal, 42)
                    .padding(.bottom, bottomInset)
                    .offset(y: hideSharedBottomBar ? 28 : 0)
                    .opacity(hideSharedBottomBar ? 0.0 : 1.0)
                    .allowsHitTesting(!hideSharedBottomBar)
                    .accessibilityHidden(hideSharedBottomBar)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: hideSharedBottomBar)
                    .zIndex(2)
            }
        }
        .sheet(isPresented: $showQueue) {
            QueueSheet()
                .presentationDetents([.fraction(0.68), .large])
                .presentationDragIndicator(.hidden)
                .presentationCornerRadius(34)
                .liquidGlassSheetPresentation()
        }
        .sheet(isPresented: $showAddSheet) {
            if let track = player.currentTrack {
                AddToPlaylistSheet(track: track)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.hidden)
                    .presentationCornerRadius(28)
                    .liquidGlassSheetPresentation()
            }
        }
        .sheet(isPresented: $showSourcesSheet) {
            if let track = player.currentTrack {
                AlternativeSourcesSheet(track: track)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.hidden)
                    .presentationCornerRadius(28)
                    .liquidGlassSheetPresentation()
            }
        }
        .sheet(isPresented: $showCreditsSheet) {
            if let track = player.currentTrack {
                TrackCreditsSheet(
                    track: track,
                    onSelectArtist: { artistName in
                        showCreditsSheet = false
                        onCollapseAndNavigate {
                            router.openArtist(artistName, returnToPlayer: true)
                        }
                    },
                    onSelectAlbum: { album in
                        showCreditsSheet = false
                        onCollapseAndNavigate {
                            router.openAlbum(album, returnToPlayer: true)
                        }
                    }
                )
                .presentationDetents([.height(TrackCreditsSheet.preferredHeight(for: track)), .medium])
                .presentationDragIndicator(.hidden)
                .presentationCornerRadius(28)
                .liquidGlassSheetPresentation()
            }
        }
        .sheet(isPresented: $showCommentsSheet) {
            if let track = player.currentTrack {
                SongCommentsSheet(track: track)
                    .presentationDetents([.medium, .large])
                    .presentationCornerRadius(28)
                    .liquidGlassSheetPresentation()
            }
        }
        .sheet(isPresented: $showLyricPosterSheet) {
            if let track = player.currentTrack {
                LyricPosterSheet(track: track, lines: player.lyricLines)
                    .presentationDetents([.large])
                    .presentationCornerRadius(28)
                    .liquidGlassSheetPresentation()
            }
        }
        .sheet(isPresented: $showXiaomanSheet) {
            XiaomanProfileCardSheet()
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(28)
        }
    }

    private static var hardwareSafeAreaInsets: UIEdgeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? scenes.first?.windows.first
        return window?.safeAreaInsets ?? UIEdgeInsets(top: 54, left: 0, bottom: 34, right: 0)
    }

    private var dragHandle: some View {
        Capsule()
            .fill(Color.white.opacity(0.48))
            .frame(width: 56, height: 5)
            .padding(.top, 8)
            .padding(.bottom, 4)
            .accessibilityLabel("下拉关闭播放页")
    }

    // MARK: Artwork — 宽 = 屏幕宽 − 48，圆角 16，独立手势卡片隔离避免 120Hz 滑动触发整页重绘掉帧

    private func artwork(width: CGFloat, isCompactLandscape: Bool = false) -> some View {
        let activeLyric: String? = {
            guard let idx = player.currentLineIndex(lookahead: 0.08),
                  player.lyricLines.indices.contains(idx) else { return nil }
            return player.lyricLines[idx].text
        }()
        return CompanionCoverParticipationLayer(
            track: player.currentTrack,
            width: width,
            isPlaying: player.isPlaying,
            activeLyricText: activeLyric,
            isCompactLayout: isCompactLandscape,
            onOpenCompanionSheet: { showXiaomanSheet = true }
        ) {
            SwipeableArtworkCard(
                trackID: player.currentTrack?.id ?? "",
                artworkURL: player.currentTrack?.artworkURL,
                width: width,
                isPlaying: player.isPlaying,
                isDismissDragging: false,
                onNext: { player.next() },
                onPrevious: { player.previous() }
            )
            .overlay {
                if let track = player.currentTrack {
                    MotionCoverOverlayView(
                        trackID: track.id,
                        title: track.displayTitle,
                        artist: track.displayArtist,
                        album: track.album,
                        isPlaying: player.isPlaying,
                        cornerRadius: 16
                    )
                }
            }
            .coverRippleTransition(triggerID: player.currentTrack?.id ?? "", cornerRadius: 16)
        }
    }

    // MARK: Title / artist — 左对齐，右侧喜欢 + "…" 菜单

    private var titleRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                MarqueeText(
                    text: player.currentTrack?.displayTitle ?? "",
                    font: .system(size: 20, weight: .bold),
                    color: Color.white,
                    speed: 32,
                    spacing: 44,
                    startDelay: 1.6,
                    fadeWidth: 14
                )
                if let track = player.currentTrack {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        showCreditsSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Text(track.displayArtist)
                                .font(.system(size: 18))
                                .foregroundStyle(Color.white.opacity(0.76))
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.white.opacity(0.42))
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            Spacer()
            if let track = player.currentTrack {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    let willLike = !library.isLiked(track)
                    library.toggleLike(track)
                    if willLike && xiaomanCompanion.isEasterEggActive {
                        heartBurstTrigger &+= 1
                    }
                } label: {
                    Image(systemName: library.isLiked(track) ? "heart.fill" : "heart")
                        .font(.title3)
                        .foregroundStyle(library.isLiked(track) ? Color.appleMusicPink : Color.white)
                        .symbolEffect(.bounce, value: library.isLiked(track))
                        .overlay {
                            CompanionHeartBurstOverlay(
                                trigger: heartBurstTrigger,
                                tint: xiaomanCompanion.themeAccentColor
                            )
                        }
                }
                Menu {
                    Button {
                        showSourcesSheet = true
                    } label: {
                        Label("切换音源", systemImage: "arrow.triangle.2.circlepath")
                    }
                    if player.currentSourceCandidateID != nil {
                        Button(role: .destructive) {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            GlassToastCenter.shared.show(
                                icon: "hand.raised.slash.fill",
                                title: "已屏蔽当前魔改/错歌源",
                                subtitle: "正在切换下一个干净音源"
                            )
                            Task { await player.reportBadCandidateAndSwitch() }
                        } label: {
                            Label("魔改/错歌 · 屏蔽并换源", systemImage: "hand.raised.slash")
                        }
                    }
                    Button {
                        showCommentsSheet = true
                    } label: {
                        Label("查看歌曲热评", systemImage: "text.bubble")
                    }
                    Button {
                        showLyricPosterSheet = true
                    } label: {
                        Label("生成歌词海报", systemImage: "photo.on.rectangle.angled")
                    }
                    Button {
                        showXiaomanSheet = true
                    } label: {
                        Label(
                            xiaomanCompanion.companionModeEnabled ? "陪听封面与搭子设置" : "自定义陪听搭子 / 换我的封面",
                            systemImage: "pawprint.fill"
                        )
                    }
                    TrackMenuButtons(track: track) {
                        showAddSheet = true
                    }
                    ShareLink(
                        item: "\(track.displayTitle) - \(track.displayArtist)",
                        subject: Text(track.displayTitle),
                        message: Text("在 GlassMusic 里听 \(track.displayTitle)")
                    ) {
                        Label("分享", systemImage: "square.and.arrow.up")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.title3)
                        .foregroundStyle(Color.white)
                }
            }
        }
    }

    // MARK: Progress — 独立 TimelineView 隔离，彻底避免拖动手势触发整页重绘

    private var qualityBadgeText: String? {
        if let source = player.resolvedSource {
            switch source {
            case .audioExtension:
                return resolvedAggregatorBadgeLabel
            case .local: return "离线无损"
            case .bilibili: return "Bilibili · HQ"
            case .kuwo: return "酷我 · 320K"
            case .netease: return "网易云 · HQ"
            case .meting: return "Meting · HQ"
            case .custom: return "自建高码率"
            case .youtube: return "YouTube · AAC"
            case .piped: return "Piped · AAC"
            case .demo: return "直连音频"
            }
        }
        return nil
    }

    private var resolvedAggregatorBadgeLabel: String {
        guard let detail = player.resolvedProviderDetail?.lowercased(), !detail.isEmpty else {
            return "聚合音源 · HQ"
        }
        if detail.contains("netease") || detail.contains("163") {
            return "聚合 · 网易云"
        }
        if detail.contains("bilibili") || detail.contains("bili") {
            return "聚合 · Bilibili"
        }
        if detail.contains("qqmusic") || detail.contains("/qq") || detail.contains("tx") {
            return "聚合 · QQ音乐"
        }
        if detail.contains("meting") {
            return "聚合 · Meting"
        }
        if detail.contains("youtube") || detail.contains("yt") {
            return "聚合 · YouTube"
        }
        if detail.contains("qishui") {
            return "聚合 · 汽水"
        }
        if let slash = detail.lastIndex(of: "/") {
            let channel = String(detail[detail.index(after: slash)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !channel.isEmpty {
                return "聚合 · \(channel)"
            }
        }
        return "聚合音源 · HQ"
    }

    // MARK: Loading / error — 中文

    private var statusSection: some View {
        ZStack {
            if player.isResolving {
                Button {
                    showSourcesSheet = true
                } label: {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Color.white)
                        Text("正在匹配最优音源…")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Color.white.opacity(0.88))
                        Text("· 换源")
                            .font(.caption.bold())
                            .foregroundStyle(Color.appleMusicPink)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            } else if let error = player.resolveError {
                HStack(spacing: 8) {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineLimit(1)
                    Button("换源") {
                        showSourcesSheet = true
                    }
                    .font(.caption.bold())
                    .foregroundStyle(Color.appleMusicPink)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.black.opacity(0.32), in: Capsule())
            } else if let error = downloads.downloadError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(Color.appleMusicPink)
                    .lineLimit(1)
            } else if let notice = downloads.downloadNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.8))
                    .lineLimit(1)
            }
        }
        .frame(height: 28)
    }

    // MARK: Controls — 全白，随机 / 循环激活态为 Apple Music 粉

    private var controlsRow: some View {
        HStack(spacing: 0) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.shuffleEnabled.toggle()
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "shuffle")
                        .font(.title3)
                        .foregroundStyle(player.shuffleEnabled ? Color.appleMusicPink : Color.white.opacity(0.88))
                    if player.shuffleEnabled && player.shuffleAlgorithm != .fisherYates {
                        Image(systemName: "sparkles")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(Color.appleMusicPink)
                            .offset(x: 6, y: -5)
                    }
                }
            }
            .buttonStyle(AppleMusicControlButtonStyle())
            .contextMenu {
                Section("随机播放算法") {
                    ForEach(ShuffleAlgorithm.allCases) { algo in
                        Button {
                            player.setShuffleAlgorithm(algo)
                        } label: {
                            Label(
                                algo.title,
                                systemImage: player.shuffleAlgorithm == algo ? "checkmark" : algo.iconName
                            )
                        }
                    }
                }
                if player.shuffleEnabled {
                    Button {
                        player.reshuffleQueue()
                    } label: {
                        Label("立即重新洗牌", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
            }
            Spacer()
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(Color.white)
            }
            .buttonStyle(AppleMusicControlButtonStyle())
            Spacer()
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                player.playPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(Color.white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 60, height: 60)
            }
            .buttonStyle(AppleMusicControlButtonStyle())
            Spacer()
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(Color.white)
            }
            .buttonStyle(AppleMusicControlButtonStyle())
            Spacer()
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.cycleRepeat()
            } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.title3)
                    .foregroundStyle(player.repeatMode == .off ? Color.white.opacity(0.88) : Color.appleMusicPink)
            }
            .buttonStyle(AppleMusicControlButtonStyle())
        }
        .padding(.horizontal, 8)
    }

    // MARK: Volume — 1:1 Apple Music 极简膨胀胶囊音量条（无丑陋系统大圆球）

    private var volumeRow: some View {
        AppleMusicVolumeSlider()
    }

    // MARK: Bottom row — 歌词 / AirPlay / 播放队列（封面页与歌词页共用同一常驻底栏，睡眠定时位于队列页）

    private var bottomRow: some View {
        HStack {
            Button {
                UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                setShowLyrics(!showLyrics)
            } label: {
                Image(systemName: showLyrics ? "quote.bubble.fill" : "quote.bubble")
                    .font(.system(size: 16, weight: showLyrics ? .semibold : .medium))
                    .foregroundStyle(showLyrics ? Color.black.opacity(0.85) : Color.white.opacity(0.9))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 34, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(showLyrics ? Color.white.opacity(0.92) : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .animation(reduceMotion ? nil : .smooth(duration: 0.26), value: showLyrics)
            .accessibilityLabel(showLyrics ? "关闭歌词" : "显示歌词")

            Spacer()

            AirPlayButtonView()
                .frame(width: 28, height: 28)

            Spacer()

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showQueue = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.88))
                        .frame(width: 34, height: 28)
                    if player.sleepEndsAt != nil {
                        Circle()
                            .fill(Color.appleMusicPink)
                            .frame(width: 6, height: 6)
                            .offset(x: -2, y: 2)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.sleepEndsAt != nil ? "播放队列（睡眠定时已开启）" : "播放队列")
        }
        .frame(height: 28)
    }

    /// Compact landscape metadata column beside square artwork (title + artist + like & more pills).
    private var compactLandscapeMetaColumn: some View {
        VStack(alignment: .leading, spacing: 6) {
            MarqueeText(
                text: player.currentTrack?.displayTitle ?? "",
                font: .system(size: 17, weight: .bold),
                color: Color.white,
                speed: 30,
                spacing: 36,
                startDelay: 1.4,
                fadeWidth: 12
            )
            if let track = player.currentTrack {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showCreditsSheet = true
                } label: {
                    HStack(spacing: 3) {
                        Text(track.displayArtist)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.76))
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.white.opacity(0.42))
                    }
                }
                .buttonStyle(.plain)

                HStack(spacing: 12) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        library.toggleLike(track)
                    } label: {
                        Image(systemName: library.isLiked(track) ? "heart.fill" : "heart")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(library.isLiked(track) ? Color.appleMusicPink : Color.white.opacity(0.92))
                            .frame(width: 32, height: 32)
                            .background(Color.white.opacity(0.12), in: Circle())
                            .symbolEffect(.bounce, value: library.isLiked(track))
                    }
                    .buttonStyle(.plain)

                    Menu {
                        Button {
                            showSourcesSheet = true
                        } label: {
                            Label("切换音源", systemImage: "arrow.triangle.2.circlepath")
                        }
                        if player.currentSourceCandidateID != nil {
                            Button(role: .destructive) {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                Task { await player.reportBadCandidateAndSwitch() }
                            } label: {
                                Label("魔改/错歌 · 屏蔽并换源", systemImage: "hand.raised.slash")
                            }
                        }
                        Button {
                            showCommentsSheet = true
                        } label: {
                            Label("查看歌曲热评", systemImage: "text.bubble")
                        }
                        Button {
                            showLyricPosterSheet = true
                        } label: {
                            Label("生成歌词海报", systemImage: "photo.on.rectangle.angled")
                        }
                        Button {
                            showXiaomanSheet = true
                        } label: {
                            Label("陪听搭子 / 自定义封面", systemImage: "pawprint.fill")
                        }
                        TrackMenuButtons(track: track) {
                            showAddSheet = true
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .frame(width: 32, height: 32)
                            .background(Color.white.opacity(0.12), in: Circle())
                    }
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Ergonomic transport controls sized for compact iPhone landscape heights (375–430pt).
    private var compactLandscapeControlsRow: some View {
        HStack(spacing: 0) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.shuffleEnabled.toggle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(player.shuffleEnabled ? Color.appleMusicPink : Color.white.opacity(0.84))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(AppleMusicControlButtonStyle())
            Spacer()
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.previous()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color.white)
            }
            .buttonStyle(AppleMusicControlButtonStyle())
            Spacer()
            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                player.playPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(Color.white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 48, height: 44)
            }
            .buttonStyle(AppleMusicControlButtonStyle())
            Spacer()
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(Color.white)
            }
            .buttonStyle(AppleMusicControlButtonStyle())
            Spacer()
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.cycleRepeat()
            } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(player.repeatMode == .off ? Color.white.opacity(0.84) : Color.appleMusicPink)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(AppleMusicControlButtonStyle())
        }
        .padding(.horizontal, 6)
    }

    /// Landscape bottom bar omits the redundant lyrics toggle (lyrics are always live on the right pane).
    private var landscapeBottomRow: some View {
        HStack {
            AirPlayButtonView()
                .frame(width: 28, height: 28)

            Spacer()

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showQueue = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 15, weight: .semibold))
                    Text("播放队列")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(Color.white.opacity(0.88))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("播放队列")
        }
        .frame(height: 28)
    }
}

// MARK: - Isolated Progress Timeline (prevents 4Hz full-player redraw during drag gestures)

private struct PlayerProgressTimelineSection: View {
    @EnvironmentObject private var player: AudioPlayerManager
    let qualityBadgeText: String?
    var isPaused: Bool = false
    let onBadgeTap: () -> Void

    @State private var isDraggingProgress = false
    @State private var dragProgress: TimeInterval = 0

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.25, paused: isPaused)) { _ in
            let current = isDraggingProgress ? dragProgress : player.currentTime()
            AppleMusicScrubber(
                currentTime: current,
                duration: max(player.duration, 1),
                isDragging: $isDraggingProgress,
                dragValue: $dragProgress,
                onSeek: { player.seek(to: $0) },
                badgeText: qualityBadgeText,
                onBadgeTap: onBadgeTap
            )
        }
    }
}

// MARK: - Pre-Blurred Ambient Background (Off-Main Metal Fluid Mesh + Translucent Fallback)

struct AmbientArtworkBackground: View {
    let url: URL?
    let isPlaying: Bool
    var isPausedForGesture: Bool = false

    var body: some View {
        FluidMetalBackdropView(
            url: url,
            isPlaying: isPlaying,
            isPausedForGesture: isPausedForGesture
        )
        .ignoresSafeArea()
    }
}

// MARK: - 1:1 Apple Music Minimal Expanding Volume Slider (KVO + Hidden MPVolumeView Bridge)

@MainActor
private final class SystemVolumeController: ObservableObject {
    @Published var volume: Float = AVAudioSession.sharedInstance().outputVolume
    weak var systemSlider: UISlider?
    private var volumeObservation: NSKeyValueObservation?
    var isUserDragging = false

    init() {
        let session = AVAudioSession.sharedInstance()
        volume = session.outputVolume
        volumeObservation = session.observe(\.outputVolume, options: [.new]) { [weak self] session, _ in
            let latest = session.outputVolume
            Task { @MainActor [weak self] in
                guard let self, !self.isUserDragging else { return }
                self.volume = latest
            }
        }
    }

    func setSystemVolume(_ newValue: Float) {
        let clamped = min(max(newValue, 0), 1)
        volume = clamped
        systemSlider?.setValue(clamped, animated: false)
        systemSlider?.sendActions(for: .touchUpInside)
    }
}

private struct HiddenSystemVolumeBridge: UIViewRepresentable {
    let controller: SystemVolumeController

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.showsRouteButton = false
        view.alpha = 0.001
        if let slider = view.subviews.first(where: { $0 is UISlider }) as? UISlider {
            controller.systemSlider = slider
        }
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {
        if controller.systemSlider == nil,
           let slider = uiView.subviews.first(where: { $0 is UISlider }) as? UISlider {
            controller.systemSlider = slider
        }
    }
}

struct AppleMusicVolumeSlider: View {
    @MainActor private static var hasWarmedSystemVolumeBridge = false
    @StateObject private var controller = SystemVolumeController()
    @State private var isDragging = false
    @State private var hitBoundary: Int = 0 // -1 min, 1 max, 0 middle
    @State private var mountVolumeBridge = AppleMusicVolumeSlider.hasWarmedSystemVolumeBridge

    private var fraction: CGFloat {
        CGFloat(min(max(controller.volume, 0), 1))
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(isDragging ? 0.95 : 0.62))
                .scaleEffect(isDragging && controller.volume <= 0.02 ? 1.22 : 1.0)

            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let trackHeight: CGFloat = isDragging ? 10 : 6

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.22))
                        .frame(height: trackHeight)
                    Capsule()
                        .fill(Color.white.opacity(isDragging ? 1.0 : 0.85))
                        .frame(width: max(width * fraction, 0), height: trackHeight)
                }
                .frame(maxHeight: .infinity)
                .overlay {
                    HorizontalSliderGestureOverlay(
                        onChanged: { pct in
                            if !mountVolumeBridge {
                                Self.hasWarmedSystemVolumeBridge = true
                                mountVolumeBridge = true
                            }
                            if !isDragging {
                                isDragging = true
                                controller.isUserDragging = true
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            }
                            let val = Float(pct)
                            controller.setSystemVolume(val)
                            if val <= 0.005, hitBoundary != -1 {
                                hitBoundary = -1
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } else if val >= 0.995, hitBoundary != 1 {
                                hitBoundary = 1
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            } else if val > 0.02 && val < 0.98 {
                                hitBoundary = 0
                            }
                        },
                        onEnded: { pct in
                            controller.setSystemVolume(Float(pct))
                            isDragging = false
                            controller.isUserDragging = false
                            hitBoundary = 0
                        }
                    )
                }
                .animation(.spring(response: 0.25, dampingFraction: 0.82), value: isDragging)
            }
            .frame(height: 24)

            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.white.opacity(isDragging ? 0.95 : 0.62))
                .scaleEffect(isDragging && controller.volume >= 0.98 ? 1.22 : 1.0)
        }
        .background {
            if mountVolumeBridge {
                HiddenSystemVolumeBridge(controller: controller)
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
            }
        }
        .task {
            guard !mountVolumeBridge else { return }
            // Defer first-ever MPVolumeView XPC init until after the 120Hz zoom transition completes.
            try? await Task.sleep(nanoseconds: 420_000_000)
            guard !Task.isCancelled else { return }
            Self.hasWarmedSystemVolumeBridge = true
            mountVolumeBridge = true
        }
        .animation(.spring(response: 0.25, dampingFraction: 0.82), value: isDragging)
    }
}

// MARK: - AirPlay button (AVRoutePickerView)

private struct AirPlayRoutePickerBridge: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.activeTintColor = .white
        view.tintColor = .white
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

struct AirPlayButtonView: View {
    @MainActor private static var hasWarmedRoutePicker = false
    @State private var mountPicker = AirPlayButtonView.hasWarmedRoutePicker

    var body: some View {
        Group {
            if mountPicker {
                AirPlayRoutePickerBridge()
            } else {
                Image(systemName: "airplayaudio")
                    .font(.title3)
                    .foregroundStyle(Color.white.opacity(0.9))
            }
        }
        .task {
            guard !mountPicker else { return }
            // Defer first-ever AVRoutePickerView XPC init so opening FullPlayerView never stalls zoom.
            try? await Task.sleep(nanoseconds: 420_000_000)
            guard !Task.isCancelled else { return }
            Self.hasWarmedRoutePicker = true
            mountPicker = true
        }
    }
}

// MARK: - Apple Music iOS 18/26 Playing Next Queue Sheet (Liquid Glass + Shuffle / Repeat / ∞ Autoplay + History)

private struct QueueSheet: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @Environment(\.dismiss) private var dismiss
    @State private var showHistory = false
    @State private var isEditingQueue = false
    @State private var trackForPlaylist: Track?

    private static let activeAccent = Color.white

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                // Subtle centered sheet grabber
                Capsule()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 36, height: 4.5)
                    .padding(.top, 10)
                    .padding(.bottom, 6)

                // 1. Clean iOS 26 Queue Header ("队列" + sleek glass pills)
                queueTitleHeader
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 12)

                // 2. Currently Playing Glass Card
                if let current = player.currentTrack {
                    nowPlayingRow(current)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 6)
                }

                // 3. Queue / History Content (always-on drag reorder like Coda IOSPlaybackQueueView, soft edge mask)
                if showHistory {
                    historyListView
                } else {
                    upcomingQueueListView
                        .environment(\.editMode, .constant(.active))
                        .progressiveVerticalScrollMask(topFraction: 0.045, bottomFraction: 0.14)
                }
            }

            // 4. Translucent Floating Liquid Glass Bottom Control Dock (multi-stop eased fade, no hard seam)
            VStack(spacing: 0) {
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.00), location: 0.00),
                        .init(color: Color.black.opacity(0.06), location: 0.35),
                        .init(color: Color.black.opacity(0.16), location: 0.72),
                        .init(color: Color.black.opacity(0.26), location: 1.00),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 28)
                .allowsHitTesting(false)

                bottomGlassControlBar
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                    .padding(.bottom, 14)
                    .background(Color.black.opacity(0.18).ignoresSafeArea(edges: .bottom))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                Rectangle()
                    .fill(.ultraThinMaterial)
                Color.black.opacity(0.16)
            }
            .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        .sheet(item: $trackForPlaylist) { track in
            AddToPlaylistSheet(track: track)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.hidden)
                .presentationCornerRadius(28)
                .liquidGlassSheetPresentation()
        }
    }

    private func headerPillBackground(isActive: Bool) -> some View {
        Capsule()
            .fill(isActive ? Color.white.opacity(0.22) : Color.white.opacity(0.08))
            .overlay(
                Capsule()
                    .strokeBorder(
                        isActive ? Color.white.opacity(0.44) : Color.white.opacity(0.12),
                        lineWidth: 0.7
                    )
            )
    }

    private var queueTitleHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(showHistory ? "播放历史" : "队列")
                .font(.title3.bold())
                .foregroundStyle(.white)

            Spacer(minLength: 6)

            // 历史播放切换胶囊
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showHistory.toggle()
                    if showHistory { isEditingQueue = false }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: showHistory ? "list.bullet" : "clock.arrow.circlepath")
                        .font(.system(size: 11.5, weight: .semibold))
                    Text(showHistory ? "队列" : "历史")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(showHistory ? .white : .white.opacity(0.84))
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(headerPillBackground(isActive: showHistory))
            }
            .buttonStyle(ScalePressButtonStyle(scale: 0.95))
            .accessibilityLabel(showHistory ? "返回队列" : "播放历史")

            // 自动续播开关胶囊（精致玻璃态，告别刺眼纯白块）
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                    player.autoPlayEnabled.toggle()
                }
                GlassToastCenter.shared.show(
                    icon: "infinity",
                    title: player.autoPlayEnabled ? "已开启自动续播" : "已关闭自动续播",
                    subtitle: player.autoPlayEnabled ? "播完后将自动推荐相似好歌" : nil
                )
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "infinity")
                        .font(.system(size: 11.5, weight: .bold))
                    Text("续播")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(player.autoPlayEnabled ? .white : .white.opacity(0.56))
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(headerPillBackground(isActive: player.autoPlayEnabled))
            }
            .buttonStyle(ScalePressButtonStyle(scale: 0.95))
            .accessibilityLabel(player.autoPlayEnabled ? "关闭自动续播" : "开启自动续播")

            if !showHistory {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                        isEditingQueue.toggle()
                    }
                } label: {
                    Text(isEditingQueue ? "完成" : "编辑")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isEditingQueue ? .white : .white.opacity(0.84))
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(headerPillBackground(isActive: isEditingQueue))
                }
                .buttonStyle(ScalePressButtonStyle(scale: 0.95))
            }
        }
    }

    private func nowPlayingRow(_ current: Track) -> some View {
        HStack(spacing: 12) {
            ArtworkView(url: current.artworkURL, size: 46, cornerRadius: 9)
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.6)
                )
                .shadow(color: .black.opacity(0.28), radius: 5, y: 2)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    NowPlayingBars(isPlaying: player.isPlaying, color: Self.activeAccent, barWidth: 2.2, spacing: 1.7, maxHeight: 11)
                    Text(current.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                let subtitle = current.album.isEmpty
                    ? current.displayArtist
                    : "\(current.displayArtist) · \(current.album)"
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.64))
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.playPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(
                        Circle()
                            .fill(Color.white.opacity(0.16))
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.7)
                            )
                    )
            }
            .buttonStyle(ScalePressButtonStyle(scale: 0.90))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(0.08))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6)
                )
        )
    }

    private func dockPillBackground(isActive: Bool) -> some View {
        Capsule()
            .fill(isActive ? Color.white.opacity(0.22) : Color.white.opacity(0.09))
            .overlay(
                Capsule()
                    .strokeBorder(
                        isActive ? Color.white.opacity(0.42) : Color.white.opacity(0.14),
                        lineWidth: 0.7
                    )
            )
    }

    private var bottomGlassControlBar: some View {
        HStack(spacing: 10) {
            // Pill 1: Shuffle (tap toggles; long-press picks algorithm)
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.shuffleEnabled.toggle()
                GlassToastCenter.shared.show(
                    icon: "shuffle",
                    title: player.shuffleEnabled ? "已开启随机播放" : "已关闭随机播放",
                    subtitle: player.shuffleEnabled ? player.shuffleAlgorithm.title : nil
                )
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(player.shuffleEnabled ? player.shuffleAlgorithm.shortLabel : "随机")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(player.shuffleEnabled ? .white : .white.opacity(0.78))
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(dockPillBackground(isActive: player.shuffleEnabled))
            }
            .buttonStyle(ScalePressButtonStyle(scale: 0.96))
            .contextMenu {
                Section("随机算法") {
                    ForEach(ShuffleAlgorithm.allCases) { algo in
                        Button {
                            player.setShuffleAlgorithm(algo)
                        } label: {
                            Label(algo.title, systemImage: player.shuffleAlgorithm == algo ? "checkmark" : algo.iconName)
                        }
                    }
                }
                if player.shuffleEnabled {
                    Button {
                        player.reshuffleQueue()
                    } label: {
                        Label("立即重新洗牌", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
            }

            // Pill 2: Repeat
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.cycleRepeat()
                GlassToastCenter.shared.show(
                    icon: player.repeatMode == .one ? "repeat.1" : "repeat",
                    title: player.repeatMode == .off ? "已关闭循环" : "已切换：\(player.repeatMode.label)"
                )
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(player.repeatMode == .off ? "循环" : player.repeatMode.label)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(player.repeatMode != .off ? .white : .white.opacity(0.78))
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(dockPillBackground(isActive: player.repeatMode != .off))
            }
            .buttonStyle(ScalePressButtonStyle(scale: 0.96))

            // Pill 3: Sleep Timer
            TimelineView(.periodic(from: .now, by: 15)) { context in
                let remainingMins: Int? = player.sleepEndsAt.map {
                    max(1, Int(ceil($0.timeIntervalSince(context.date) / 60)))
                }
                Menu {
                    ForEach([15, 30, 45, 60], id: \.self) { mins in
                        Button {
                            player.setSleepTimer(minutes: mins)
                            GlassToastCenter.shared.show(icon: "moon.zzz.fill", title: "已设置睡眠定时：\(mins) 分钟后暂停")
                        } label: {
                            Label("\(mins) 分钟", systemImage: "moon.zzz")
                        }
                    }
                    if remainingMins != nil {
                        Divider()
                        Button(role: .destructive) {
                            player.setSleepTimer(minutes: nil)
                            GlassToastCenter.shared.show(icon: "moon.zzz", title: "已关闭睡眠定时")
                        } label: {
                            Label("关闭定时器", systemImage: "xmark.circle")
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: remainingMins != nil ? "moon.zzz.fill" : "moon.zzz")
                            .font(.system(size: 13.5, weight: .semibold))
                        Text(remainingMins.map { "\($0)m" } ?? "定时")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(remainingMins != nil ? .white : .white.opacity(0.78))
                    .frame(maxWidth: .infinity)
                    .frame(height: 42)
                    .background(dockPillBackground(isActive: remainingMins != nil))
                }
                .buttonStyle(ScalePressButtonStyle(scale: 0.96))
            }
        }
    }

    private var upcomingQueueListView: some View {
        let upcoming = player.upcomingQueueEntries
        let manualUpcoming = upcoming.filter { !player.autoPlayAddedIDs.contains($0.track.id) }
        let autoUpcoming = upcoming.filter { player.autoPlayAddedIDs.contains($0.track.id) }
        let showManualSection = !manualUpcoming.isEmpty || (!player.autoPlayEnabled && autoUpcoming.isEmpty)

        return List {
            // Section 1: Continue Playing (transparent grouped header — clean and breathable)
            if showManualSection {
                Section {
                    if manualUpcoming.isEmpty {
                        HStack(spacing: 10) {
                            if player.isExtendingQueue {
                                ProgressView().tint(.white)
                                Text("正在根据当前曲风延伸推荐相似歌曲…")
                                    .font(.footnote)
                                    .foregroundStyle(.white.opacity(0.72))
                            } else {
                                Image(systemName: "music.note.list")
                                    .foregroundStyle(.white.opacity(0.62))
                                Text("待播清单为空，开启上方「续播」可自动推荐相似好歌")
                                    .font(.footnote)
                                    .foregroundStyle(.white.opacity(0.68))
                            }
                        }
                        .padding(.vertical, 6)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    } else {
                        ForEach(manualUpcoming, id: \.queueIndex) { entry in
                            queueTrackRow(entry: entry, isAutoRecommended: false)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        player.removeFromQueue(at: IndexSet(integer: entry.queueIndex))
                                    } label: {
                                        Label("移除", systemImage: "trash")
                                    }
                                }
                        }
                        .onMove { source, dest in
                            player.moveUpcomingTrack(entries: manualUpcoming, fromOffsets: source, toOffset: dest)
                        }
                    }
                } header: {
                    HStack(spacing: 8) {
                        Text(player.shuffleEnabled ? "继续播放 · \(player.shuffleAlgorithm.shortLabel)序" : "继续播放")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.88))
                            .textCase(nil)

                        if !manualUpcoming.isEmpty {
                            Text("\(manualUpcoming.count) 首")
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.55))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.white.opacity(0.08), in: Capsule())
                        }

                        Spacer()

                        if !manualUpcoming.isEmpty {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                player.clearUpcomingQueue()
                            } label: {
                                Text("清除")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.white.opacity(0.76))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Color.white.opacity(0.09), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .textCase(nil)
                        }
                    }
                    .padding(.top, 2)
                    .padding(.bottom, 4)
                }
                .listSectionSeparator(.hidden)
            }

            // Section 2: ∞ AutoPlay Similar Music
            if player.autoPlayEnabled {
                Section {
                    if autoUpcoming.isEmpty && player.isExtendingQueue {
                        HStack(spacing: 10) {
                            ProgressView().tint(.white)
                            Text("正在发现相似好歌…")
                                .font(.footnote)
                                .foregroundStyle(.white.opacity(0.72))
                        }
                        .padding(.vertical, 6)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    } else if autoUpcoming.isEmpty {
                        Text("当前歌单/队列播完后，将自动接续相似推荐")
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.58))
                            .padding(.vertical, 6)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    } else {
                        ForEach(autoUpcoming, id: \.queueIndex) { entry in
                            queueTrackRow(entry: entry, isAutoRecommended: true)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        player.removeFromQueue(at: IndexSet(integer: entry.queueIndex))
                                    } label: {
                                        Label("移除", systemImage: "trash")
                                    }
                                }
                        }
                        .onMove { source, dest in
                            player.moveUpcomingTrack(entries: autoUpcoming, fromOffsets: source, toOffset: dest)
                        }
                    }
                } header: {
                    HStack(spacing: 6) {
                        Image(systemName: "infinity")
                            .font(.caption.bold())
                            .foregroundStyle(.white.opacity(0.75))
                        Text(manualUpcoming.isEmpty ? "接下来自动续播 · 相似推荐" : "自动播放 · 相似推荐")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.88))
                            .textCase(nil)
                        Spacer()
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            Task { await player.refreshAutoPlayRecommendations() }
                        } label: {
                            Label("换一批", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white.opacity(0.78))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(Color.white.opacity(0.09), in: Capsule())
                                .textCase(nil)
                        }
                        .buttonStyle(.plain)
                        .disabled(player.isExtendingQueue)
                    }
                    .padding(.top, 2)
                    .padding(.bottom, 4)
                }
                .listSectionSeparator(.hidden)
            }
        }
        .listStyle(.grouped)
        .listSectionSpacing(6)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 0, for: .scrollContent)
        .contentMargins(.bottom, 76, for: .scrollContent)
    }

    private func queueTrackRow(entry: (queueIndex: Int, track: Track), isAutoRecommended: Bool) -> some View {
        HStack(spacing: 12) {
            if isEditingQueue {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.easeInOut(duration: 0.2)) {
                        player.removeFromQueue(at: IndexSet(integer: entry.queueIndex))
                    }
                } label: {
                    Image(systemName: "minus.circle.fill")
                        .font(.system(size: 19))
                        .foregroundStyle(Color(red: 1.0, green: 0.28, blue: 0.28))
                }
                .buttonStyle(.plain)
                .transition(.move(edge: .leading).combined(with: .opacity))
            }

            Button {
                guard !isEditingQueue else { return }
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                Task {
                    await player.jumpToQueueIndex(entry.queueIndex)
                }
            } label: {
                HStack(spacing: 12) {
                    ArtworkView(url: entry.track.artworkURL, size: 46, cornerRadius: 9)
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.5)
                        )
                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(entry.track.displayTitle)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        HStack(spacing: 5) {
                            if isAutoRecommended {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.65))
                            }
                            Text(entry.track.displayArtist)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.60))
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isEditingQueue {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    player.playNext(entry.track)
                    GlassToastCenter.shared.show(icon: "text.insert", title: "已置顶为下一首", subtitle: entry.track.displayTitle)
                } label: {
                    Image(systemName: "arrow.up.to.line")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("置顶为下一首")
            } else {
                Menu {
                    TrackMenuButtons(
                        track: entry.track,
                        onAddToPlaylist: { trackForPlaylist = entry.track }
                    )
                    Section {
                        Button(role: .destructive) {
                            player.removeFromQueue(at: IndexSet(integer: entry.queueIndex))
                        } label: {
                            Label("从待播清单移除", systemImage: "minus.circle")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.50))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
            }
        }
        .listRowInsets(EdgeInsets(top: 7, leading: 18, bottom: 7, trailing: 14))
        .listRowBackground(Color.clear)
        .listRowSeparatorTint(.white.opacity(0.08))
        .alignmentGuide(.listRowSeparatorLeading) { _ in 58 }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                player.removeFromQueue(at: IndexSet(integer: entry.queueIndex))
            } label: {
                Label("移除", systemImage: "trash")
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.playNext(entry.track)
            } label: {
                Label("插播", systemImage: "text.insert")
            }
            .tint(Color.appleMusicPink)
        }
        .contextMenu {
            TrackMenuButtons(
                track: entry.track,
                onAddToPlaylist: { trackForPlaylist = entry.track }
            )
            Section {
                Button(role: .destructive) {
                    player.removeFromQueue(at: IndexSet(integer: entry.queueIndex))
                } label: {
                    Label("从待播清单移除", systemImage: "minus.circle")
                }
            }
        }
    }

    private var historyListView: some View {
        List {
            Section {
                if library.recentTracks.isEmpty {
                    Text("暂无最近播放记录")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.62))
                        .padding(.vertical, 6)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(library.recentTracks.prefix(30)) { track in
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            Task {
                                await player.play(track: track, in: library.recentTracks)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkView(url: track.artworkURL, size: 46, cornerRadius: 9)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.5)
                                    )
                                VStack(alignment: .leading, spacing: 2.5) {
                                    Text(track.displayTitle)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text(track.displayArtist)
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.60))
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 7, leading: 18, bottom: 7, trailing: 14))
                        .listRowBackground(Color.clear)
                        .listRowSeparatorTint(.white.opacity(0.08))
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 58 }
                        .contextMenu {
                            TrackMenuButtons(
                                track: track,
                                onAddToPlaylist: { trackForPlaylist = track }
                            )
                        }
                    }
                }
            } header: {
                HStack(spacing: 8) {
                    Text("最近播放历史")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.88))
                        .textCase(nil)
                    if !library.recentTracks.isEmpty {
                        Text("\(min(library.recentTracks.count, 30)) 首")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.08), in: Capsule())
                    }
                }
                .padding(.top, 2)
                .padding(.bottom, 4)
            }
            .listSectionSeparator(.hidden)
        }
        .listStyle(.grouped)
        .listSectionSpacing(6)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 0, for: .scrollContent)
        .contentMargins(.bottom, 76, for: .scrollContent)
    }
}

// MARK: - Alternative sources sheet (Spotube 切换音源)

private struct AlternativeSourcesSheet: View {
    let track: Track
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var candidates: [AudioService.AudioCandidate] = []
    @State private var isLoading = true

    private var pillBackground: Color {
        colorScheme == .dark ? Color.white.opacity(0.16) : Color.primary.opacity(0.08)
    }

    private var emphasisPillBackground: Color {
        colorScheme == .dark ? Color.white.opacity(0.24) : Color.accentColor.opacity(0.14)
    }

    private var activeRowHighlight: Color {
        colorScheme == .dark ? Color.white.opacity(0.10) : Color.primary.opacity(0.06)
    }

    private var highConfidenceColor: Color {
        colorScheme == .dark ? Color(red: 0.34, green: 0.88, blue: 0.56) : Color(red: 0.08, green: 0.56, blue: 0.28)
    }

    private func isCurrentlyPlaying(_ item: AudioService.AudioCandidate) -> Bool {
        guard player.currentTrack?.id == track.id else { return false }
        if let activeID = player.currentSourceCandidateID {
            if activeID == item.id { return true }
            if let vid = item.videoID, !vid.isEmpty,
               (activeID == "yt:\(vid)" || activeID == "ytm:\(vid)" || activeID.hasSuffix(":\(vid)")) {
                return true
            }
            if let rid = item.kuwoRid, !rid.isEmpty, activeID == "kuwo:\(rid)" {
                return true
            }
        }
        if let detail = player.resolvedProviderDetail?.lowercased() {
            if let bvid = item.bvid?.lowercased(), detail.contains(bvid) { return true }
            if let rid = item.kuwoRid?.lowercased(), detail.contains("kuwo:\(rid)") { return true }
            if let sid = item.neteaseSongID, detail.contains("\(sid)") { return true }
            if let vid = item.videoID?.lowercased(), detail.contains(vid) { return true }
        }
        if let pinned = PinnedSourceStore.pinned(for: track),
           pinned.sourceRaw == item.source.rawValue,
           player.resolvedSource == item.source {
            if let b = item.bvid, b == pinned.bvid { return true }
            if let r = item.kuwoRid, r == pinned.kuwoRid { return true }
            if let s = item.neteaseSongID, s == pinned.neteaseSongID { return true }
            if let v = item.videoID, v == pinned.videoID { return true }
        }
        return false
    }

    var body: some View {
        NavigationStack {
            List {
                Section("当前音源与播放策略") {
                    HStack(spacing: 12) {
                        Image(systemName: "waveform.circle.fill")
                            .font(.title2)
                            .foregroundStyle(player.resolvedSource != nil ? Color.accentColor : Color.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(player.resolvedSource?.label ?? (player.isResolving ? "正在自动匹配最优音源…" : "尚未解析"))
                                .font(.subheadline.bold())
                                .foregroundStyle(.primary)
                            if let title = player.currentSourceTitle, !title.isEmpty {
                                Text("\(title)\(player.currentSourceArtist.map { " · \($0)" } ?? "")")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.primary.opacity(0.82))
                                    .lineLimit(2)
                            }
                            Text(player.resolvedProviderDetail ?? "按已启用扩展优先级自动解析，异常时无缝回退")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if PinnedSourceStore.pinned(for: track) != nil {
                            Button {
                                PinnedSourceStore.unpin(for: track)
                                Task { await player.retryCurrentTrack(preservingPosition: true) }
                                dismiss()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "pin.slash.fill")
                                    Text("取消锁定")
                                }
                                .font(.caption2.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.primary, in: Capsule())
                                .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button {
                                Task { await player.retryCurrentTrack(preservingPosition: true) }
                                dismiss()
                            } label: {
                                Text("重连当前进度")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(pillBackground, in: Capsule())
                                    .foregroundStyle(.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    HStack(spacing: 10) {
                        Toggle(isOn: $player.autoStallFallbackEnabled) {
                            Label("播中卡顿自动换源", systemImage: "bolt.horizontal.circle")
                                .font(.caption.weight(.medium))
                        }
                        .tint(Color(red: 0.96, green: 0.24, blue: 0.44))
                    }
                }

                if isLoading && candidates.isEmpty {
                    Section("候选音源") {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在并发搜索 Bilibili / 酷我 / 网易云 / YouTube 候选音源…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 6)
                    }
                } else if candidates.isEmpty {
                    Section("候选音源") {
                        Text("未找到可用的替代音源，请检查网络或扩展设置。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section("候选音源（点击立即切换并锁定）") {
                        if isLoading {
                            HStack(spacing: 10) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("正在补充更多音源…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .listRowBackground(Color.clear)
                        }
                        let bestOriginalID = candidates.first(where: { !$0.isLikelyNonOriginal })?.id
                        ForEach(candidates) { item in
                            let active = isCurrentlyPlaying(item)
                            Button {
                                player.startSwitchSource(to: item)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            if active {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .font(.caption.bold())
                                                    .foregroundStyle(Color.accentColor)
                                            }
                                            Text(item.title)
                                                .font(.subheadline.bold())
                                                .foregroundStyle(Color.primary)
                                                .lineLimit(1)
                                        }
                                        HStack(spacing: 6) {
                                            Text(item.source.label)
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(pillBackground, in: Capsule())
                                                .foregroundStyle(.primary)
                                            if active {
                                                Text("当前播放")
                                                    .font(.caption2.bold())
                                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                                    .background(Color.primary, in: Capsule())
                                                    .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                                            } else if item.id == bestOriginalID {
                                                Text("推荐原唱")
                                                    .font(.caption2.bold())
                                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                                    .background(emphasisPillBackground, in: Capsule())
                                                    .foregroundStyle(colorScheme == .dark ? Color.white : Color.accentColor)
                                            } else if item.isLikelyNonOriginal {
                                                Text("翻唱/伴奏")
                                                    .font(.caption2.bold())
                                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                                    .background(pillBackground.opacity(0.7), in: Capsule())
                                                    .foregroundStyle(.secondary)
                                            }
                                            Text(item.artist)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 4) {
                                        Text("匹配 \(Int(item.confidence * 100))%")
                                            .font(.caption2.bold())
                                            .foregroundStyle(item.confidence >= 0.6 && !item.isLikelyNonOriginal ? highConfidenceColor : Color.secondary)
                                        if let dur = item.duration, dur > 0 {
                                            Text(dur.mmss)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .monospacedDigit()
                                        }
                                    }
                                }
                                .padding(.vertical, 6)
                                .padding(.horizontal, 12)
                                .background(
                                    active ? activeRowHighlight : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                )
                            }
                            .listRowInsets(EdgeInsets(top: 3, leading: 12, bottom: 3, trailing: 12))
                            .listRowBackground(Color.clear)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.clear)
            .navigationTitle("音源与播放控制")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
            .task {
                var seen = Set<String>()
                var merged: [AudioService.AudioCandidate] = []
                for await batch in AudioService.searchCandidatesStream(for: track) {
                    guard !Task.isCancelled else { break }
                    for item in batch where seen.insert(item.id).inserted {
                        merged.append(item)
                    }
                    candidates = merged.sorted { lhs, rhs in
                        let la = isCurrentlyPlaying(lhs)
                        let ra = isCurrentlyPlaying(rhs)
                        if la != ra { return la }
                        if lhs.isLikelyNonOriginal != rhs.isLikelyNonOriginal {
                            return !lhs.isLikelyNonOriginal
                        }
                        return lhs.confidence > rhs.confidence
                    }
                }
                isLoading = false
            }
        }
    }
}

// MARK: - Spotify-style Liquid Glass Track Credits Sheet (Artists + Album)

private struct TrackCreditsSheet: View {
    let track: Track
    let onSelectArtist: (String) -> Void
    let onSelectAlbum: (PublicAlbum) -> Void

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var spotify: SpotifyService
    @State private var artistAvatars: [String: URL] = [:]
    @State private var resolvedAlbum: PublicAlbum?

    private var artists: [String] {
        let list = track.artistList
        if !list.isEmpty { return list }
        let fallback = ArtistNormalizer.primaryArtist(from: track.displayArtist)
        return fallback.isEmpty ? [] : [fallback]
    }

    static func isLikelyPlaylistOrChartName(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let lower = trimmed.lowercased()
        let exactBlacklist: Set<String> = [
            "未知专辑", "unknown album", "每周新发现", "discover weekly",
            "release radar", "热门排行榜", "热歌榜", "新歌榜", "飙升榜", "原创榜",
            "抖音排行榜", "汽水抖音热歌榜", "我喜欢的音乐", "liked songs",
            "网易云歌单", "youtube 歌单"
        ]
        if exactBlacklist.contains(lower) { return true }
        let keywordBlacklist = ["daily mix", "歌单", "排行榜", "热歌榜", "飙升榜", "电台"]
        return keywordBlacklist.contains { lower.contains($0) }
    }

    private var directAlbumTitle: String {
        let raw = TextDisplayConverter.display(track.album).trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.isLikelyPlaylistOrChartName(raw) ? "" : raw
    }

    private var displayedAlbum: PublicAlbum? {
        if let resolvedAlbum {
            return resolvedAlbum
        }
        if !directAlbumTitle.isEmpty {
            return PublicAlbum(
                id: 0,
                title: directAlbumTitle,
                artist: track.displayArtist,
                artworkURL: track.artworkURL,
                trackCount: 0,
                releaseYear: nil,
                spotifyAlbumID: track.spotifyAlbumID
            )
        }
        return nil
    }

    static func preferredHeight(for track: Track) -> CGFloat {
        let artistCount = max(1, track.artistList.count)
        // Reserve room for 1 album row (either direct or asynchronously resolved)
        let rows = artistCount + 1
        return min(380, max(168, CGFloat(rows) * 66 + 44))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                ForEach(artists, id: \.self) { name in
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onSelectArtist(name)
                    } label: {
                        HStack(spacing: 14) {
                            artistAvatar(for: name)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(TextDisplayConverter.display(name))
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text("艺人")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.white.opacity(0.65))
                            }
                            Spacer()
                            Text("查看")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .liquidGlassCapsule(interactive: true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if let album = displayedAlbum {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onSelectAlbum(album)
                    } label: {
                        HStack(spacing: 14) {
                            ArtworkView(url: album.artworkURL ?? track.artworkURL, size: 46, cornerRadius: 8)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(album.title)
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Text(album.title.lowercased().contains("ep") ? "EP" : "专辑")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.white.opacity(0.65))
                            }
                            Spacer()
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                library.toggleLike(track)
                                GlassToastCenter.shared.show(
                                    icon: library.isLiked(track) ? "checkmark.circle.fill" : "heart.slash",
                                    title: library.isLiked(track) ? "已加入我喜欢的音乐" : "已取消喜欢",
                                    subtitle: track.displayTitle
                                )
                            } label: {
                                Image(systemName: library.isLiked(track) ? "checkmark.circle.fill" : "plus.circle")
                                    .font(.system(size: 22, weight: .regular))
                                    .foregroundStyle(library.isLiked(track) ? Color.appleMusicPink : .white.opacity(0.85))
                            }
                            .buttonStyle(.plain)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 24)
            .padding(.bottom, 16)
        }
        .scrollContentBackground(.hidden)
        .task(id: track.id) {
            for name in artists {
                if let cached = TrackCreditsCache.artistAvatars[name] {
                    artistAvatars[name] = cached
                }
            }
            if let cachedAlbum = TrackCreditsCache.resolvedAlbums[track.id] {
                resolvedAlbum = cachedAlbum
            }

            let needsAlbumLookup = resolvedAlbum == nil && (directAlbumTitle.isEmpty || track.spotifyAlbumID == nil)
            async let spotifyAlbumTask: PublicAlbum? = needsAlbumLookup
                ? spotify.fetchAlbumForTrack(track)
                : nil

            for name in artists {
                if Task.isCancelled { break }
                if artistAvatars[name] != nil { continue }
                let results = await AggregatedSearchService.searchAll(query: name)
                if let matched = results.artists.first(where: { $0.artworkURL != nil })?.artworkURL {
                    TrackCreditsCache.artistAvatars[name] = matched
                    artistAvatars[name] = matched
                }
            }

            if !Task.isCancelled, needsAlbumLookup {
                if let spAlbum = await spotifyAlbumTask {
                    TrackCreditsCache.resolvedAlbums[track.id] = spAlbum
                    withAnimation(.easeInOut(duration: 0.2)) {
                        resolvedAlbum = spAlbum
                    }
                } else if !spotify.isLoggedIn && directAlbumTitle.isEmpty {
                    let primaryArtist = ArtistNormalizer.primaryArtist(from: track.displayArtist)
                    if let exact = await PublicMetadataService.searchExactAlbumForTrack(
                        title: track.title,
                        artist: primaryArtist,
                        fallbackArtwork: track.artworkURL
                    ), !Self.isLikelyPlaylistOrChartName(exact.title) {
                        TrackCreditsCache.resolvedAlbums[track.id] = exact
                        withAnimation(.easeInOut(duration: 0.2)) {
                            resolvedAlbum = exact
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func artistAvatar(for name: String) -> some View {
        if let url = artistAvatars[name] ?? (artists.count == 1 ? track.artworkURL : nil) {
            ArtworkView(url: url, size: 46, cornerRadius: 23)
        } else {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.24), Color.white.opacity(0.10)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 46, height: 46)
        }
    }
}

@MainActor
private enum TrackCreditsCache {
    static var artistAvatars: [String: URL] = [:]
    static var resolvedAlbums: [String: PublicAlbum] = [:]
}

/// 独立隔离的封面左右滑动切歌卡片：
/// 1) 轴对齐固定阴影 + compositingGroup 避免 120Hz 拖动时每帧离屏重算旋转阴影导致掉帧；
/// 2) 软阻尼位移上限 + 渐隐缩放，防止封面滑出屏幕边缘被生硬切割。
private struct SwipeableArtworkCard: View {
    let trackID: String
    let artworkURL: URL?
    let width: CGFloat
    let isPlaying: Bool
    let isDismissDragging: Bool
    let onNext: () -> Void
    let onPrevious: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset: CGFloat = 0
    @State private var dragOpacity: Double = 1.0
    @State private var isHorizontalDragging = false
    @State private var playBounceScale: CGFloat = 1.0
    @State private var bounceTask: Task<Void, Never>?

    private func triggerPlayBounce() {
        guard !reduceMotion else { return }
        bounceTask?.cancel()
        bounceTask = Task { @MainActor in
            withAnimation(.easeOut(duration: 0.17)) {
                playBounceScale = 1.055
            }
            try? await Task.sleep(nanoseconds: 170_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.spring(duration: 0.42, bounce: 0.24)) {
                playBounceScale = 1.0
            }
        }
    }

    private func dampedOffset(for rawDX: CGFloat) -> CGFloat {
        // Rubber-band curve capped well inside screen bounds so the cover never clips at left/right edges
        let maxTravel = min(width * 0.24, 72)
        let normalized = rawDX / max(width * 0.55, 1)
        return maxTravel * CGFloat(tanh(Double(normalized)))
    }

    var body: some View {
        let maxTravel = max(min(width * 0.24, 72), 1)
        let progress = min(abs(dragOffset) / maxTravel, 1.0)
        ArtworkView(
            url: artworkURL,
            size: width,
            cornerRadius: 14
        )
        .compositingGroup()
        .shadow(
            color: Color.black.opacity(isPlaying ? 0.48 : 0.18),
            radius: isPlaying ? 22 : 10,
            x: 0,
            y: isPlaying ? 12 : 5
        )
        .scaleEffect((isPlaying ? 1.0 : 0.74) * playBounceScale * (1.0 - progress * 0.06))
        .opacity(dragOpacity * (1.0 - progress * 0.30))
        .offset(x: dragOffset)
        .animation(reduceMotion ? nil : .smooth(duration: 0.48), value: isPlaying)
        .onChange(of: isPlaying) { oldVal, newVal in
            if !oldVal && newVal {
                triggerPlayBounce()
            }
        }
        .onDisappear {
            bounceTask?.cancel()
        }
        .overlay {
            HorizontalArtworkPanOverlay(
                isEnabled: !isDismissDragging,
                onChanged: { dx in
                    isHorizontalDragging = true
                    dragOffset = dampedOffset(for: dx)
                },
                onEnded: { dx, velocityX in
                    guard isHorizontalDragging else { return }
                    isHorizontalDragging = false

                    let predicted = dx + velocityX * 0.22
                    let goNext = dx < -58 || predicted < -145
                    let goPrev = dx > 58 || predicted > 145
                    if goNext || goPrev {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        let exitOffset: CGFloat = goNext ? -min(width * 0.22, 64) : min(width * 0.22, 64)
                        withAnimation(.easeOut(duration: 0.12)) {
                            dragOffset = exitOffset
                            dragOpacity = 0.0
                        }
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 120_000_000)
                            if goNext { onNext() } else { onPrevious() }
                            var tx = Transaction()
                            tx.disablesAnimations = true
                            withTransaction(tx) {
                                dragOffset = goNext ? min(width * 0.14, 42) : -min(width * 0.14, 42)
                                dragOpacity = 0.0
                            }
                            withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.88)) {
                                dragOffset = 0
                                dragOpacity = 1.0
                            }
                        }
                    } else {
                        withAnimation(.interactiveSpring(response: 0.26, dampingFraction: 0.86)) {
                            dragOffset = 0
                            dragOpacity = 1.0
                        }
                    }
                }
            )
        }
    }
}

/// Direction-locked UIKit horizontal pan overlay for the artwork card.
/// Unlike SwiftUI `DragGesture`, `gestureRecognizerShouldBegin(_:)` rejects vertical drags
/// up-front so pulling down on the album cover seamlessly drives iOS 26's native zoom dismiss.
struct HorizontalArtworkPanOverlay: UIViewRepresentable {
    let isEnabled: Bool
    let onChanged: @MainActor (CGFloat) -> Void
    let onEnded: @MainActor (CGFloat, CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled, onChanged: onChanged, onEnded: onEnded)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.delegate = context.coordinator
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onChanged = onChanged
        context.coordinator.onEnded = onEnded
    }

    /// Strict horizontal direction lock so thumb-arc downward pulls on the album art
    /// always pass straight through to iOS 26's native `.navigationTransition(.zoom)` dismiss.
    nonisolated static func shouldBeginHorizontalPan(velocity: CGPoint, translation: CGPoint) -> Bool {
        // Any noticeable downward pull immediately yields to native zoom dismiss.
        if velocity.y > 45 || translation.y > 14 {
            return false
        }
        let absVX = abs(velocity.x)
        let absVY = abs(velocity.y)
        guard absVX > absVY * 2.0, absVX > 65 else {
            return false
        }
        let absTX = abs(translation.x)
        let absTY = abs(translation.y)
        if absTX > 0 || absTY > 0 {
            guard absTX >= absTY * 1.6 else { return false }
        }
        return true
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled: Bool
        var onChanged: @MainActor (CGFloat) -> Void
        var onEnded: @MainActor (CGFloat, CGFloat) -> Void

        init(
            isEnabled: Bool,
            onChanged: @escaping @MainActor (CGFloat) -> Void,
            onEnded: @escaping @MainActor (CGFloat, CGFloat) -> Void
        ) {
            self.isEnabled = isEnabled
            self.onChanged = onChanged
            self.onEnded = onEnded
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: pan.view)
            let t = pan.translation(in: pan.view)
            return HorizontalArtworkPanOverlay.shouldBeginHorizontalPan(velocity: v, translation: t)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Never make parent system zoom-dismiss pan wait for our horizontal card swipe to fail.
            false
        }

        @objc func handlePan(_ pan: UIPanGestureRecognizer) {
            let translation = pan.translation(in: pan.view)
            let velocity = pan.velocity(in: pan.view)
            switch pan.state {
            case .began, .changed:
                // Bail out early if a slight horizontal jitter turns into a clear downward pull.
                if abs(translation.x) < 28 && translation.y > 16 && translation.y > abs(translation.x) * 1.2 {
                    pan.isEnabled = false
                    pan.isEnabled = true
                    onEnded(0, 0)
                    return
                }
                onChanged(translation.x)
            case .ended, .cancelled, .failed:
                onEnded(translation.x, velocity.x)
            default:
                break
            }
        }
    }
}

/// Direction-locked UIKit horizontal slider gesture overlay shared by progress & volume bars.
/// Rejects vertical drags up-front in `gestureRecognizerShouldBegin(_:)` so pulling down
/// anywhere in the middle of the full-screen player reliably drives iOS 26's native zoom dismiss.
struct HorizontalSliderGestureOverlay: UIViewRepresentable {
    let onChanged: @MainActor (CGFloat) -> Void
    let onEnded: @MainActor (CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onChanged: onChanged, onEnded: onEnded)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.delegate = context.coordinator
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        view.addGestureRecognizer(pan)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)

        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onChanged = onChanged
        context.coordinator.onEnded = onEnded
    }

    nonisolated static func shouldBeginHorizontalScrub(velocity: CGPoint, translation: CGPoint) -> Bool {
        if velocity.y > 55 || translation.y > 14 {
            return false
        }
        return abs(velocity.x) > abs(velocity.y) * 1.35
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onChanged: @MainActor (CGFloat) -> Void
        var onEnded: @MainActor (CGFloat) -> Void

        init(
            onChanged: @escaping @MainActor (CGFloat) -> Void,
            onEnded: @escaping @MainActor (CGFloat) -> Void
        ) {
            self.onChanged = onChanged
            self.onEnded = onEnded
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            let t = pan.translation(in: pan.view)
            // Only claim horizontal scrubbing; let vertical pulls pass through to system zoom dismiss.
            return HorizontalSliderGestureOverlay.shouldBeginHorizontalScrub(velocity: v, translation: t)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            false
        }

        private func fraction(for gesture: UIGestureRecognizer) -> CGFloat {
            guard let view = gesture.view, view.bounds.width > 0 else { return 0 }
            let x = gesture.location(in: view).x
            return min(max(x / view.bounds.width, 0), 1)
        }

        @objc func handlePan(_ pan: UIPanGestureRecognizer) {
            let pct = fraction(for: pan)
            switch pan.state {
            case .began, .changed:
                onChanged(pct)
            case .ended, .cancelled, .failed:
                onEnded(pct)
            default:
                break
            }
        }

        @objc func handleTap(_ tap: UITapGestureRecognizer) {
            guard tap.state == .ended else { return }
            let pct = fraction(for: tap)
            onChanged(pct)
            onEnded(pct)
        }
    }
}
