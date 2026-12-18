import SwiftUI

// MARK: - Synced lyrics view
//
// Current line is highlighted and kept centered. Tap a line to seek.
// The +/-0.5s offset compensates for sources whose timestamps run
// consistently early or late.

struct LyricsView: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @Environment(\.dismiss) private var dismiss
    @AppStorage("GlassMusic.showLyricsTranslation") private var showTranslation = true
    @State private var showSearchSheet = false

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            if player.lyricLines.isEmpty {
                emptyState
            } else {
                lyricsScrollBody
            }
            bottomControlBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            AmbientArtworkBackground(
                url: player.currentTrack?.artworkURL,
                isPlaying: player.isPlaying
            )
        }
        .sheet(isPresented: $showSearchSheet) {
            LyricsSearchSheet(initialQuery: defaultQuery)
        }
    }

    private var defaultQuery: String {
        guard let track = player.currentTrack else { return "" }
        return "\(track.title) \(track.artist)".trimmingCharacters(in: .whitespaces)
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            ArtworkView(url: player.currentTrack?.artworkURL, size: 42, cornerRadius: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(player.currentTrack?.displayTitle ?? "歌词")
                    .font(.headline)
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                Text(player.currentTrack?.displayArtist ?? "")
                    .font(.caption)
                    .foregroundStyle(Color.white.opacity(0.7))
                    .lineLimit(1)
            }
            Spacer()
            if player.lyricsHasTranslation {
                Button {
                    showTranslation.toggle()
                } label: {
                    Text("译")
                        .font(.subheadline.bold())
                        .foregroundStyle(showTranslation ? Color.white : Color.white.opacity(0.6))
                        .frame(width: 32, height: 32)
                        .background(showTranslation ? Color.appleMusicPink : Color.white.opacity(0.16), in: Circle())
                }
            }
            Button {
                showSearchSheet = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline.bold())
                    .foregroundStyle(Color.white)
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.16), in: Circle())
            }
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.bold())
                    .foregroundStyle(Color.white)
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.16), in: Circle())
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "quote.bubble")
                .font(.system(size: 42))
                .foregroundStyle(Color.white.opacity(0.6))
            Text("暂未找到匹配歌词")
                .font(.headline)
                .foregroundStyle(Color.white)
            Button("手动搜索替换歌词") {
                showSearchSheet = true
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.appleMusicPink)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var lyricsScrollBody: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { _ in
            let currentIndex = player.currentLineIndex()
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        ForEach(player.lyricLines) { line in
                            let isCurrent = line.index == currentIndex
                            VStack(alignment: .leading, spacing: 6) {
                                Text(line.text)
                                    .font(isCurrent ? .system(size: 26, weight: .bold) : .system(size: 21, weight: .semibold))
                                    .foregroundStyle(Color.white)
                                if showTranslation, let trans = line.translation, !trans.isEmpty {
                                    Text(trans)
                                        .font(isCurrent ? .body.weight(.medium) : .subheadline)
                                        .foregroundStyle(Color.white.opacity(0.78))
                                }
                            }
                            .scaleEffect(isCurrent ? 1.03 : 0.96, anchor: .leading)
                            .opacity(isCurrent ? 1.0 : 0.42)
                            .blur(radius: isCurrent || !player.lyricsSynced ? 0 : 1.4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: isCurrent)
                            .id(line.index)
                            .onTapGesture {
                                if line.time >= 0 { player.seek(to: line.time) }
                            }
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.vertical, 80)
                }
                .onChange(of: currentIndex) { _, newValue in
                    if let newValue {
                        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
                            proxy.scrollTo(newValue, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private var bottomControlBar: some View {
        HStack(spacing: 14) {
            Button("−0.5s") { player.adjustLyricsOffset(by: -0.5) }
                .font(.caption.bold())
                .foregroundStyle(Color.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.16), in: Capsule())
            Text(String(format: "%+.1fs", player.lyricsOffset))
                .font(.caption.monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.85))
            Button("+0.5s") { player.adjustLyricsOffset(by: 0.5) }
                .font(.caption.bold())
                .foregroundStyle(Color.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.16), in: Capsule())
            Spacer()
            if !player.lyricsSourceName.isEmpty {
                Text(player.lyricsSourceName)
                    .font(.caption2)
                    .foregroundStyle(Color.white.opacity(0.65))
                    .lineLimit(1)
            }
            Button { player.playPause() } label: {
                Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 32))
                    .foregroundStyle(Color.white)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }
}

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
                    Text("输入歌名或艺人搜索替代歌词（LRCLIB + 网易云双语）")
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
