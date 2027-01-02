import SwiftUI
import UIKit

// MARK: - Apple Music Style Lyric Poster Share Card

struct LyricPosterSheet: View {
    let track: Track
    let lines: [LyricLine]
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var companion = XiaomanCompanionStore.shared

    @State private var selectedIndices: Set<Int> = []
    @State private var coverImage: UIImage?
    @State private var renderedPoster: UIImage?
    @State private var includeCompanionStamp: Bool = XiaomanCompanionStore.shared.companionModeEnabled

    private var selectedLines: [LyricLine] {
        lines.filter { selectedIndices.contains($0.index) }.sorted { $0.index < $1.index }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                posterCardView
                    .frame(maxWidth: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .shadow(color: .black.opacity(0.28), radius: 18, y: 10)
                    .padding(.top, 8)

                if companion.companionModeEnabled {
                    Toggle(isOn: $includeCompanionStamp) {
                        HStack(spacing: 8) {
                            CompanionAvatarView(size: 22, cornerRadius: 11, isCircular: true)
                            Text("附带 \(companion.shortDisplayName) 陪听印章")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .toggleStyle(MonochromeSwitchToggleStyle(activeTint: companion.themeAccentColor))
                    .padding(.horizontal, 20)
                }

                if lines.isEmpty {
                    Text("当前歌曲暂无歌词，可生成封面卡片分享")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("点击下方勾选 1~6 句歌词（已选 \(selectedIndices.count)/6）")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    List(lines) { line in
                        let isSelected = selectedIndices.contains(line.index)
                        Button {
                            toggleSelection(line.index)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(isSelected ? Color.appleMusicPink : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(line.text)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                    if let trans = line.translation, !trans.isEmpty {
                                        Text(trans)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("歌词海报")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if let poster = renderedPoster {
                        ShareLink(
                            item: Image(uiImage: poster),
                            preview: SharePreview("\(track.displayTitle) - 歌词海报", image: Image(uiImage: poster))
                        ) {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
            .task {
                if selectedIndices.isEmpty {
                    let initial = lines.prefix(3).map(\.index)
                    selectedIndices = Set(initial)
                }
                if let url = track.artworkURL {
                    coverImage = await ArtworkImageCache.shared.image(for: url)
                }
                renderPosterImage()
            }
            .onChange(of: selectedIndices) { _, _ in
                renderPosterImage()
            }
            .onChange(of: includeCompanionStamp) { _, _ in
                renderPosterImage()
            }
        }
    }

    private func toggleSelection(_ index: Int) {
        if selectedIndices.contains(index) {
            selectedIndices.remove(index)
        } else if selectedIndices.count < 6 {
            selectedIndices.insert(index)
        }
    }

    private var posterCardView: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.14, green: 0.12, blue: 0.22),
                    Color(red: 0.08, green: 0.08, blue: 0.12),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if let coverImage {
                Image(uiImage: coverImage)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 36)
                    .opacity(0.42)
                    .clipped()
            }

            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    if let coverImage {
                        Image(uiImage: coverImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 52, height: 52)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.15))
                            .frame(width: 52, height: 52)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(track.displayTitle)
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(track.displayArtist)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(1)
                    }
                    Spacer()
                }

                VStack(alignment: .leading, spacing: 10) {
                    if selectedLines.isEmpty {
                        Text("“\(track.displayTitle)”")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.white)
                    } else {
                        ForEach(selectedLines) { line in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(line.text)
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundStyle(.white)
                                    .lineSpacing(3)
                                if let trans = line.translation, !trans.isEmpty {
                                    Text(trans)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.72))
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 6)

                HStack {
                    Image(systemName: "waveform")
                        .font(.caption2)
                    Text("GlassMusic")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    if includeCompanionStamp && companion.companionModeEnabled {
                        HStack(spacing: 5) {
                            CompanionAvatarView(size: 18, cornerRadius: 9, isCircular: true)
                                .overlay(Circle().strokeBorder(companion.themeAccentColor, lineWidth: 1))
                            Text("\(companion.shortDisplayName) 陪听")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.86))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(companion.themeAccentColor.opacity(0.22), in: Capsule())
                    }
                }
                .foregroundStyle(.white.opacity(0.55))
            }
            .padding(22)
        }
    }

    @MainActor
    private func renderPosterImage() {
        let renderer = ImageRenderer(
            content: posterCardView
                .frame(width: 340)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        )
        renderer.scale = 3.0
        renderedPoster = renderer.uiImage
    }
}
