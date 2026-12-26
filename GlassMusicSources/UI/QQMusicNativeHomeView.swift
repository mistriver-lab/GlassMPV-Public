import SwiftUI

// MARK: - 1:1 QQ音乐原版主页视图

struct QQMusicNativeHomeView: View {
    let feed: PlatformNativeHomeFeed
    let isSignedIn: Bool
    let accountName: String?
    let onRequestLogin: () -> Void
    let onSyncAccount: () -> Void

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @State private var selectedRegionChip = "全部"
    @State private var addSheetTrack: Track?

    private let brandGreen = HomeRecommendationSource.qqMusic.brandAccentColor

    private var plazaShelf: NativeHomeShelf? {
        feed.shelves.first { $0.id == "qq:plaza" }
    }

    private var accountShelf: NativeHomeShelf? {
        feed.shelves.first { $0.id == "qq:account" }
    }

    private var chartShelf: NativeHomeShelf? {
        feed.shelves.first { $0.id == "qq:charts" }
    }

    private var regionShelf: NativeHomeShelf? {
        feed.shelves.first { $0.id == "qq:regions" }
    }

    private var regionChips: [String] {
        var list = ["全部"]
        if let cards = regionShelf?.cards {
            for card in cards {
                let short = card.title.replacingOccurrences(of: "榜", with: "")
                if !list.contains(short) { list.append(short) }
            }
        }
        return list
    }

    private var filteredRegionCards: [NativeHomePlaylistCard] {
        let cards = regionShelf?.cards ?? []
        guard selectedRegionChip != "全部" else { return cards }
        return cards.filter { $0.title.contains(selectedRegionChip) }
    }

    private var todayBadge: String {
        let cal = Calendar.current
        return "\(cal.component(.month, from: Date()))月\(cal.component(.day, from: Date()))日"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            // 1. 账号绑定与同步横幅
            accountBanner

            // 2. QQ音乐原版首屏核心双卡：每日30首 + 猜你喜欢电台
            heroCardsRow

            // 3. 根据你的口味推荐（QQ音乐标志性3行横向单曲翻页）
            if !feed.dailyTracks.isEmpty {
                tasteRecommendationsPager
            }

            // 4. 官方歌单广场（真实 musicu.fcg 推荐歌单，告别纯排行榜）
            if let shelf = plazaShelf, !shelf.cards.isEmpty {
                playlistShelfSection(title: shelf.title, cards: shelf.cards)
            }

            // 5. 登录态专属：我的 QQ 音乐歌单
            if let shelf = accountShelf, !shelf.cards.isEmpty {
                playlistShelfSection(title: shelf.title, cards: shelf.cards)
            }

            // 5. QQ音乐巅峰榜（原版左图右前3首曲目大卡）
            if let shelf = chartShelf, !shelf.cards.isEmpty {
                peakChartsSection(cards: shelf.cards)
            }

            // 6. 地区与分类精选（带顶部胶囊切换）
            if !filteredRegionCards.isEmpty {
                regionDiscoverySection
            }
        }
        .sheet(item: $addSheetTrack) { track in
            AddToPlaylistSheet(track: track)
        }
    }

    // MARK: - Account Banner

    private var accountBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: isSignedIn ? "checkmark.seal.fill" : "music.quarternote.3")
                .font(.title3)
                .foregroundStyle(isSignedIn ? brandGreen : .black)
                .frame(width: 38, height: 38)
                .background(brandGreen.opacity(isSignedIn ? 0.16 : 0.92), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(isSignedIn ? "QQ音乐已绑定\(accountName.map { " · \($0)" } ?? "")" : "绑定 QQ 音乐账号")
                    .font(.subheadline.weight(.semibold))
                Text(isSignedIn ? "已同步自建歌单、我喜欢曲库与每日30首" : "扫码或 QQ 号免密同步个人歌单、红心与专属推荐")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(isSignedIn ? "同步歌单" : "去绑定") {
                if isSignedIn {
                    onSyncAccount()
                } else {
                    onRequestLogin()
                }
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(isSignedIn ? brandGreen : .black)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(isSignedIn ? brandGreen.opacity(0.16) : brandGreen, in: Capsule())
        }
        .padding(12)
        .liquidGlassCard(cornerRadius: 16)
        .padding(.horizontal, 20)
    }

    // MARK: - Hero Row (每日30首 + 猜你喜欢电台)

    private var heroCardsRow: some View {
        HStack(spacing: 12) {
            NavigationLink {
                AppleMusicPlaylistDetailView(
                    playlistID: nil,
                    title: "每日30首",
                    subtitle: "QQ音乐今日精选更新",
                    artworkURL: feed.dailyTracks.first?.artworkURL,
                    initialTracks: feed.dailyTracks,
                    accentTint: brandGreen
                )
            } label: {
                ZStack(alignment: .bottomLeading) {
                    ArtworkView(url: feed.dailyTracks.first?.artworkURL, size: 170, cornerRadius: 16)
                        .frame(maxWidth: .infinity)
                        .frame(height: 152)
                        .clipped()
                    LinearGradient(
                        colors: [brandGreen.opacity(0.45), Color.black.opacity(0.86)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(todayBadge)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(brandGreen, in: Capsule())
                            Spacer()
                            Button {
                                if let first = feed.dailyTracks.first {
                                    Task { await player.play(track: first, in: feed.dailyTracks) }
                                }
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.caption.bold())
                                    .foregroundStyle(.black)
                                    .frame(width: 30, height: 30)
                                    .background(Color.white, in: Circle())
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                        Text("每日30首")
                            .font(.headline.bold())
                            .foregroundStyle(.white)
                        Text("今日已为你更新")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.78))
                    }
                    .padding(14)
                }
                .frame(height: 152)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(ScalePressButtonStyle())

            Button {
                let pool = feed.secondaryTracks.isEmpty ? feed.dailyTracks : feed.secondaryTracks
                if let seed = pool.randomElement() {
                    Task { await player.startRadio(from: seed) }
                }
            } label: {
                ZStack(alignment: .bottomLeading) {
                    ArtworkView(url: feed.secondaryTracks.first?.artworkURL ?? feed.dailyTracks.dropFirst().first?.artworkURL, size: 170, cornerRadius: 16)
                        .frame(maxWidth: .infinity)
                        .frame(height: 152)
                        .clipped()
                    LinearGradient(
                        colors: [Color(red: 0.08, green: 0.42, blue: 0.34).opacity(0.65), Color.black.opacity(0.88)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.title3)
                                .foregroundStyle(brandGreen)
                            Spacer()
                            Text("雷达")
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.white.opacity(0.18), in: Capsule())
                        }
                        Spacer()
                        Text("猜你喜欢")
                            .font(.headline.bold())
                            .foregroundStyle(.white)
                        Text("个性电台即刻开播")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.78))
                    }
                    .padding(14)
                }
                .frame(height: 152)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(ScalePressButtonStyle())
        }
        .padding(.horizontal, 20)
    }

    // MARK: - 3-Row Taste Recommendations Pager

    private var tasteRecommendationsPager: some View {
        let tracks = feed.dailyTracks
        let cols = stride(from: 0, to: min(tracks.count, 18), by: 3).map { idx in
            Array(tracks[idx..<min(idx + 3, tracks.count)])
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(isSignedIn ? "大家都在听 · 结合你的口味" : "精选宝藏单曲")
                    .font(.title3.bold())
                Spacer()
                Button {
                    if let first = tracks.first {
                        Task { await player.play(track: first, in: tracks) }
                    }
                } label: {
                    Label("播放全部", systemImage: "play.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(brandGreen, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(Array(cols.enumerated()), id: \.offset) { _, col in
                        VStack(spacing: 10) {
                            ForEach(col) { track in
                                HStack(spacing: 10) {
                                    Button {
                                        Task { await player.play(track: track, in: tracks) }
                                    } label: {
                                        HStack(spacing: 10) {
                                            ArtworkView(url: track.artworkURL, size: 48, cornerRadius: 8)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(track.displayTitle)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(player.currentTrack?.id == track.id ? brandGreen : .primary)
                                                    .lineLimit(1)
                                                Text(track.displayArtist)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                            Spacer(minLength: 4)
                                        }
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        addSheetTrack = track
                                    } label: {
                                        Image(systemName: "ellipsis")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 28, height: 28)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .frame(width: 292)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - Peak Charts (左图右前3首预览大卡)

    private func peakChartsSection(cards: [NativeHomePlaylistCard]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("QQ音乐巅峰榜")
                .font(.title3.bold())
                .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(cards) { card in
                        NavigationLink {
                            AppleMusicPlaylistDetailView(
                                playlistID: nil,
                                title: card.title,
                                subtitle: card.subtitle,
                                artworkURL: card.artworkURL,
                                initialTracks: card.tracks,
                                accentTint: brandGreen
                            )
                        } label: {
                            HStack(spacing: 12) {
                                ArtworkView(url: card.artworkURL, size: 92, cornerRadius: 12)
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(card.title)
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    ForEach(Array(card.tracks.prefix(3).enumerated()), id: \.element.id) { idx, t in
                                        HStack(spacing: 5) {
                                            Text("\(idx + 1)")
                                                .font(.caption2.bold())
                                                .foregroundStyle(idx == 0 ? brandGreen : .secondary)
                                            Text("\(t.displayTitle) - \(t.displayArtist)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .frame(width: 290)
                            .liquidGlassCard(cornerRadius: 16)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - Region Discovery with Filter Chips

    private var regionDiscoverySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("地区与风向广场")
                .font(.title3.bold())
                .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(regionChips, id: \.self) { chip in
                        let isSel = selectedRegionChip == chip
                        Button {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                selectedRegionChip = chip
                            }
                        } label: {
                            Text(chip)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(isSel ? .black : .white)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 6)
                                .background(isSel ? brandGreen : Color.white.opacity(0.11), in: Capsule())
                        }
                        .buttonStyle(ScalePressButtonStyle(scale: 0.94))
                    }
                }
                .padding(.horizontal, 20)
            }

            playlistShelfSection(title: nil, cards: filteredRegionCards)
        }
    }

    private func playlistShelfSection(title: String?, cards: [NativeHomePlaylistCard]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                HStack {
                    Text(title)
                        .font(.title3.bold())
                    Spacer()
                    NavigationLink {
                        PlatformShelfGridView(title: title, cards: cards, accent: brandGreen)
                    } label: {
                        Text("更多")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 20)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(cards) { card in
                        NavigationLink {
                            AppleMusicPlaylistDetailView(
                                playlistID: nil,
                                title: card.title,
                                subtitle: card.subtitle,
                                artworkURL: card.artworkURL,
                                initialTracks: card.tracks,
                                accentTint: brandGreen
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(url: card.artworkURL, size: 132, cornerRadius: 12)
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6))
                                Text(TextDisplayConverter.display(card.title))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Text(card.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 132, alignment: .leading)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }
}
