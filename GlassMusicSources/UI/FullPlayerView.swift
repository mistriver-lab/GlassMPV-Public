import AVKit
import MediaPlayer
import SwiftUI
import UIKit

// Apple Music 粉色，用于随机 / 循环的激活态和迷你播放器的进度条。
// 注意：绝不在 .foregroundStyle 里写 .accentColor（那曾导致 CI 崩溃），
// 永远写 Color.appleMusicPink 或 Color.white 这类完整写法。
extension Color {
    static let appleMusicPink = Color(red: 0.98, green: 0.18, blue: 0.28)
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
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.displayTitle)
                                .font(.system(size: isInline ? 14 : 15, weight: .semibold))
                                .foregroundStyle(Color.primary)
                                .lineLimit(1)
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
                    if value.translation.height < -22, player.currentTrack != nil {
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
    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var downloads: DownloadManager

    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var showAddSheet = false
    @State private var showSourcesSheet = false
    @State private var isDraggingProgress = false
    @State private var dragProgress: TimeInterval = 0
    @State private var dismissDragOffset: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            ZStack {
                AmbientArtworkBackground(
                    url: player.currentTrack?.artworkURL,
                    isPlaying: player.isPlaying
                )

                if showLyrics {
                    AppleMusicLyricsContent(
                        onCloseLyrics: {
                            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                                showLyrics = false
                            }
                        },
                        onShowQueue: { showQueue = true },
                        showsQueueButton: true
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
                } else {
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        VStack(spacing: 16) {
                            dragHandle
                            Spacer(minLength: 8)
                            artwork(width: min(geo.size.width - 48, geo.size.height * 0.43))
                            Spacer(minLength: 8)
                            titleRow
                            progressSection
                            statusSection
                            controlsRow
                            volumeRow
                            bottomRow
                        }
                        .padding(.horizontal, 26)
                        .padding(.top, 8)
                        .padding(.bottom, 16)
                        .frame(width: geo.size.width, height: geo.size.height)
                    }
                    .transition(.opacity)
                }
            }
            .offset(y: max(dismissDragOffset, 0))
            .gesture(
                DragGesture(minimumDistance: 24)
                    .onChanged { value in
                        guard !showLyrics, value.translation.height > 0,
                              abs(value.translation.height) > abs(value.translation.width) else { return }
                        dismissDragOffset = value.translation.height
                    }
                    .onEnded { value in
                        guard !showLyrics else { return }
                        if value.translation.height > 110 {
                            dismissDragOffset = 0
                            onCollapse()
                        } else {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                                dismissDragOffset = 0
                            }
                        }
                    }
            )
            .sheet(isPresented: $showQueue) {
                QueueSheet()
            }
            .sheet(isPresented: $showAddSheet) {
                if let track = player.currentTrack {
                    AddToPlaylistSheet(track: track)
                }
            }
            .sheet(isPresented: $showSourcesSheet) {
                if let track = player.currentTrack {
                    AlternativeSourcesSheet(track: track)
                }
            }
        }
    }

    private var dragHandle: some View {
        Capsule()
            .fill(Color.white.opacity(0.36))
            .frame(width: 38, height: 5)
            .padding(.top, 6)
            .padding(.bottom, 4)
            .contentShape(Rectangle().inset(by: -12))
            .onTapGesture(perform: onCollapse)
    }

    // MARK: Artwork — 宽 = 屏幕宽 − 48，圆角 12

    private func artwork(width: CGFloat) -> some View {
        ArtworkView(
            url: player.currentTrack?.artworkURL,
            size: width,
            cornerRadius: 16
        )
        .scaleEffect(player.isPlaying ? 1.0 : 0.82)
        .shadow(color: Color.black.opacity(player.isPlaying ? 0.55 : 0.3), radius: player.isPlaying ? 28 : 14, x: 0, y: 12)
        .animation(.spring(response: 0.48, dampingFraction: 0.72), value: player.isPlaying)
    }

    // MARK: Title / artist — 左对齐，右侧喜欢 + "…" 菜单

    private var titleRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(player.currentTrack?.displayTitle ?? "")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                Text(player.currentTrack?.displayArtist ?? "")
                    .font(.system(size: 18))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .lineLimit(1)
            }
            Spacer()
            if let track = player.currentTrack {
                Button {
                    library.toggleLike(track)
                } label: {
                    Image(systemName: library.isLiked(track) ? "heart.fill" : "heart")
                        .font(.title3)
                        .foregroundStyle(library.isLiked(track) ? Color.appleMusicPink : Color.white)
                }
                Menu {
                    Button {
                        showSourcesSheet = true
                    } label: {
                        Label("切换音源", systemImage: "arrow.triangle.2.circlepath")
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
                    Menu(sleepTimerLabel) {
                        Button("关闭") { player.setSleepTimer(minutes: nil) }
                        ForEach([15, 30, 60], id: \.self) { minutes in
                            Button("\(minutes) 分钟") { player.setSleepTimer(minutes: minutes) }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.title3)
                        .foregroundStyle(Color.white)
                }
            }
        }
    }

    private var sleepTimerLabel: String {
        guard let endsAt = player.sleepEndsAt else { return "睡眠定时" }
        let remaining = max(endsAt.timeIntervalSinceNow, 0)
        let total = Int(remaining)
        return "睡眠定时（还剩 \(total / 60):\(String(format: "%02d", total % 60))）"
    }

    // MARK: Progress — 已播时间在左，剩余时间带减号在右

    private var displayedTime: TimeInterval {
        isDraggingProgress ? dragProgress : player.currentTime()
    }

    private var qualityBadgeText: String? {
        if let source = player.resolvedSource {
            switch source {
            case .local: return "离线无损"
            case .bilibili: return "Bilibili · HQ"
            case .netease: return "网易云 · HQ"
            case .custom: return "自建高码率"
            case .youtube: return "YouTube · AAC"
            case .piped: return "Piped · Opus"
            case .demo: return "直连音频"
            }
        }
        return nil
    }

    private var progressSection: some View {
        AppleMusicScrubber(
            currentTime: displayedTime,
            duration: max(player.duration, 1),
            isDragging: $isDraggingProgress,
            dragValue: $dragProgress,
            onSeek: { player.seek(to: $0) },
            badgeText: qualityBadgeText,
            onBadgeTap: { showSourcesSheet = true }
        )
    }

    private var remainingText: String {
        let duration = player.duration
        guard duration > 0 else { return "-0:00" }
        let remaining = max(duration - displayedTime, 0)
        return "-" + remaining.mmss
    }

    // MARK: Loading / error — 中文

    private var statusSection: some View {
        Group {
            if player.isResolving {
                ProgressView("正在加载音频…")
                    .tint(Color.white)
                    .foregroundStyle(Color.white.opacity(0.8))
            } else if let error = player.resolveError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Color.appleMusicPink)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            } else if let error = downloads.downloadError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(Color.appleMusicPink)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            } else if let notice = downloads.downloadNotice {
                Text(notice)
                    .font(.footnote)
                    .foregroundStyle(Color.white.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
        }
        .frame(minHeight: 20)
    }

    // MARK: Controls — 全白，随机 / 循环激活态为 Apple Music 粉

    private var controlsRow: some View {
        HStack(spacing: 0) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                player.shuffleEnabled.toggle()
            } label: {
                Image(systemName: "shuffle")
                    .font(.title3)
                    .foregroundStyle(player.shuffleEnabled ? Color.appleMusicPink : Color.white.opacity(0.88))
            }
            .buttonStyle(AppleMusicControlButtonStyle())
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

    // MARK: Volume — 系统音量条，两侧扬声器图标

    private var volumeRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.75))
            SystemVolumeView()
                .frame(height: 28)
                .padding(.horizontal, 10)
                .background(Color.white.opacity(0.14), in: Capsule())
            Image(systemName: "speaker.wave.3.fill")
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.75))
        }
    }

    // MARK: Bottom row — 歌词 / AirPlay / 睡眠定时 / 播放列表

    private var bottomRow: some View {
        HStack(spacing: 28) {
            Button {
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                    showLyrics = true
                }
            } label: {
                Image(systemName: "quote.bubble")
                    .font(.title3)
                    .foregroundStyle(Color.white.opacity(0.9))
            }
            Spacer()
            AirPlayButtonView()
                .frame(width: 28, height: 28)
            Spacer()
            Menu {
                Button("关闭") { player.setSleepTimer(minutes: nil) }
                ForEach([15, 30, 45, 60], id: \.self) { minutes in
                    Button("\(minutes) 分钟") { player.setSleepTimer(minutes: minutes) }
                }
            } label: {
                Image(systemName: player.sleepEndsAt == nil ? "moon.zzz" : "moon.zzz.fill")
                    .font(.title3)
                    .foregroundStyle(player.sleepEndsAt == nil ? Color.white.opacity(0.9) : Color.appleMusicPink)
            }
            Spacer()
            Button {
                showQueue = true
            } label: {
                Image(systemName: "list.bullet")
                    .font(.title3)
                    .foregroundStyle(Color.white.opacity(0.9))
            }
        }
        .padding(.horizontal, 12)
    }
}

// MARK: - Dynamic ambient background (Apple Music multi-layer glow)

struct AmbientArtworkBackground: View {
    let url: URL?
    let isPlaying: Bool
    @State private var drift = false
    @State private var loadedImage: UIImage?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.14, green: 0.10, blue: 0.22), Color(red: 0.04, green: 0.04, blue: 0.07)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                if let loadedImage {
                    ZStack {
                        Image(uiImage: loadedImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .scaleEffect(drift ? 1.65 : 1.42)
                            .offset(x: drift ? 34 : -28, y: drift ? -26 : 28)
                            .saturation(1.45)
                            .blur(radius: 76)
                            .opacity(0.88)
                        Image(uiImage: loadedImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .scaleEffect(drift ? 1.42 : 1.62)
                            .rotationEffect(.degrees(drift ? 22 : -18))
                            .saturation(1.6)
                            .blur(radius: 98)
                            .blendMode(.plusLighter)
                            .opacity(0.32)
                    }
                    .transition(.opacity.animation(.easeInOut(duration: 0.5)))
                }
                LinearGradient(
                    colors: [Color.black.opacity(0.18), Color.black.opacity(0.32), Color.black.opacity(0.58)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .task(id: url) {
            guard let url else {
                loadedImage = nil
                return
            }
            if let img = await ArtworkImageCache.shared.image(for: url), !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.45)) {
                    loadedImage = img
                }
            }
        }
        .onAppear { startDriftIfNeeded() }
        .onChange(of: isPlaying) { _, _ in startDriftIfNeeded() }
    }

    private func startDriftIfNeeded() {
        withAnimation(isPlaying ? .easeInOut(duration: 9).repeatForever(autoreverses: true) : .easeOut(duration: 0.8)) {
            drift = isPlaying
        }
    }
}

// MARK: - System volume slider (MPVolumeView, no engine change)

private struct SystemVolumeView: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView()
        view.showsRouteButton = false
        view.tintColor = .white
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}

// MARK: - AirPlay button (AVRoutePickerView)

struct AirPlayButtonView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.activeTintColor = .white
        view.tintColor = .white
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

// MARK: - Queue sheet

private struct QueueSheet: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(player.queue) { track in
                    Button {
                        Task {
                            await player.play(track: track, in: player.queue)
                            dismiss()
                        }
                    } label: {
                        HStack {
                            TrackRow(track: track)
                            if track.id == player.currentTrack?.id {
                                Image(systemName: "waveform")
                                    .foregroundStyle(Color.appleMusicPink)
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    player.removeFromQueue(at: offsets)
                }
            }
            .listStyle(.plain)
            .navigationTitle("播放列表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Alternative sources sheet (Spotube 切换音源)

private struct AlternativeSourcesSheet: View {
    let track: Track
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [AudioService.AudioCandidate] = []
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            Group {
                if isLoading && candidates.isEmpty {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在并发搜索 Bilibili / 网易云 / YouTube 候选音源…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if candidates.isEmpty {
                    Text("未找到可用的替代音源，请检查网络或代理设置。")
                        .foregroundStyle(.secondary)
                        .padding()
                } else {
                    List {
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
                        ForEach(candidates) { item in
                            Button {
                                player.startSwitchSource(to: item)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title)
                                            .font(.subheadline.bold())
                                            .foregroundStyle(Color.primary)
                                            .lineLimit(1)
                                        HStack(spacing: 6) {
                                            Text(item.source.label)
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 6).padding(.vertical, 2)
                                                .background(Color.appleMusicPink.opacity(0.22), in: Capsule())
                                                .foregroundStyle(Color.appleMusicPink)
                                            if item.isLikelyNonOriginal {
                                                Text("疑似翻唱/伴奏")
                                                    .font(.caption2.bold())
                                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                                    .background(Color.orange.opacity(0.20), in: Capsule())
                                                    .foregroundStyle(Color.orange)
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
                                            .foregroundStyle(item.confidence >= 0.6 && !item.isLikelyNonOriginal ? Color.green : Color.orange)
                                        if let dur = item.duration, dur > 0 {
                                            Text(dur.mmss)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .monospacedDigit()
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("切换音源")
            .navigationBarTitleDisplayMode(.inline)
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
