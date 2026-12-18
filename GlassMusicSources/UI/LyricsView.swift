import SwiftUI

// MARK: - Synced lyrics view
//
// Current line is highlighted and kept centered. Tap a line to seek.
// The +/-0.5s offset compensates for sources whose timestamps run
// consistently early or late.

struct LyricsView: View {
    @EnvironmentObject private var player: AudioPlayerManager

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                offsetRow
                    .padding()

                if player.lyricLines.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "text.quote")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("这首歌没有找到歌词。")
                            .foregroundStyle(.secondary)
                        Text("不影响播放。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        let currentIndex = player.currentLineIndex()
                        ScrollViewReader { proxy in
                            ScrollView {
                                VStack(alignment: .leading, spacing: 18) {
                                    ForEach(player.lyricLines) { line in
                                        let isCurrent = line.index == currentIndex
                                        Text(line.text)
                                            .font(isCurrent ? .title3.bold() : .body)
                                            .foregroundStyle(isCurrent ? .primary : .secondary)
                                            .opacity(isCurrent ? 1 : 0.55)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .id(line.index)
                                            .onTapGesture {
                                                if line.time >= 0 {
                                                    player.seek(to: line.time)
                                                }
                                            }
                                    }
                                }
                                .padding(.horizontal, 24)
                                .padding(.vertical, 32)
                            }
                            .onChange(of: currentIndex) { _, newValue in
                                if let newValue {
                                    withAnimation(.easeInOut(duration: 0.35)) {
                                        proxy.scrollTo(newValue, anchor: .center)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle(player.lyricsSynced ? "歌词" : "歌词（未同步）")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var offsetRow: some View {
        HStack(spacing: 16) {
            Text("同步偏移")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            Button("−0.5s") { player.adjustLyricsOffset(by: -0.5) }
                .buttonStyle(.bordered)
            Text(String(format: "%+.1fs", player.lyricsOffset))
                .monospacedDigit()
                .frame(minWidth: 56)
            Button("+0.5s") { player.adjustLyricsOffset(by: 0.5) }
                .buttonStyle(.bordered)
        }
    }
}
