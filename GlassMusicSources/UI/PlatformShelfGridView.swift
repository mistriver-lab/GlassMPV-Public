import SwiftUI

/// "查看全部" 落地页：以双列网格展示某个平台首页货架里的全部歌单卡片。
struct PlatformShelfGridView: View {
    let title: String
    let cards: [NativeHomePlaylistCard]
    var accent: Color = .white

    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
                ForEach(cards) { card in
                    NavigationLink {
                        AppleMusicPlaylistDetailView(
                            playlistID: nil,
                            title: card.title,
                            subtitle: card.subtitle,
                            artworkURL: card.artworkURL,
                            initialTracks: card.tracks,
                            accentTint: accent
                        )
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            FlexibleArtworkView(url: card.artworkURL, cornerRadius: 12)
                                .aspectRatio(1, contentMode: .fit)
                                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.6))
                            Text(TextDisplayConverter.display(card.title))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text("\(card.tracks.count) 首歌曲 · \(card.subtitle)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(ScalePressButtonStyle())
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 110)
        }
        .progressiveTopEdgeFade(.systemBackground)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
