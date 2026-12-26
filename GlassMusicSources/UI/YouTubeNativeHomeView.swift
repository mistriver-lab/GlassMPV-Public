import SwiftUI

// MARK: - 1:1 YouTube Music 原版主页视图

struct YouTubeNativeHomeView: View {
    let feed: PlatformNativeHomeFeed
    let isSignedIn: Bool
    let isSessionIncomplete: Bool
    let onRequestLogin: () -> Void
    let onSyncAccount: () -> Void

    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @State private var selectedMood: MoodFilter = .all
    @State private var moodTracksCache: [MoodFilter: [Track]] = [:]
    @State private var isLoadingMood = false
    @State private var addSheetTrack: Track?

    private let brandRed = HomeRecommendationSource.youtube.brandAccentColor

    enum MoodFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case energize = "活力"
        case relax = "放松"
        case workout = "运动"
        case focus = "专注"
        case commute = "通勤"

        var id: String { rawValue }
    }

    private var listenAgainPool: [Track] {
        // 优先使用 YouTube Music 账号真实 FEmusic_home「再次聆听」，未登录时退回本地最近播放
        if let accountCard = feed.shelves.flatMap(\.cards).first(where: { $0.id == "yt:account:listen_again" }),
           !accountCard.tracks.isEmpty {
            return Array(accountCard.tracks.prefix(6))
        }
        if !feed.secondaryTracks.isEmpty && isSignedIn {
            return Array(feed.secondaryTracks.prefix(6))
        }
        return Array(library.recentTracks.prefix(6))
    }

    private var quickPicksTracks: [Track] {
        if selectedMood != .all, let remote = moodTracksCache[selectedMood], !remote.isEmpty {
            return remote
        }
        let base = feed.dailyTracks
        switch selectedMood {
        case .all:
            return base
        case .energize:
            return base.reversed()
        case .relax:
            return Array(base.dropFirst(min(3, base.count))) + Array(base.prefix(min(3, base.count)))
        case .workout:
            return ShuffleEngine.spreadTracks(base)
        case .focus:
            return Array(base.dropFirst(min(6, base.count))) + Array(base.prefix(min(6, base.count)))
        case .commute:
            return base
        }
    }

    private func loadMoodFeedIfNeeded(_ mood: MoodFilter) {
        guard mood != .all, moodTracksCache[mood] == nil else { return }
        isLoadingMood = true
        Task {
            let tracks = await YouTubeSyncPlugin.fetchMoodQuickPicks(moodKey: mood.rawValue, limit: 20)
            await MainActor.run {
                if !tracks.isEmpty {
                    moodTracksCache[mood] = tracks
                }
                isLoadingMood = false
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            // 1. 原版 YouTube Music 顶部情绪/活动胶囊栏（白底黑字高对比选中态）
            moodChipBar

            // 2. 账号绑定与同步横幅
            accountBanner

            // 3. 原版「再次聆听 / Listen again」3×2 紧凑封面网格
            if !listenAgainPool.isEmpty {
                listenAgainSection
            }

            // 4. 原版「快速点播 / Quick picks」4行横向翻页单曲滑块
            if !quickPicksTracks.isEmpty {
                quickPicksSection
            }

            // 5. 原版圆形艺人推荐横滑行
            if !feed.topArtists.isEmpty {
                youtubeArtistsShelf
            }

            // 6. 原版账号货架 & 音乐精选（为你打造的合辑 / 遗忘的精选 / 官方 MV 等）
            ForEach(feed.shelves) { shelf in
                let displayCards = shelf.cards.filter { $0.id != "yt:account:listen_again" }
                if !displayCards.isEmpty {
                    youtubeShelfSection(title: shelf.title, cards: displayCards)
                }
            }
        }
        .sheet(item: $addSheetTrack) { track in
            AddToPlaylistSheet(track: track)
        }
    }

    // MARK: - Mood Chips

    private var moodChipBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(MoodFilter.allCases) { mood in
                    let isSel = selectedMood == mood
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                            selectedMood = mood
                        }
                        loadMoodFeedIfNeeded(mood)
                    } label: {
                        Text(mood.rawValue)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSel ? Color.black : Color.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                isSel ? Color.white : Color.white.opacity(0.12),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                    }
                    .buttonStyle(ScalePressButtonStyle(scale: 0.94))
                }
            }
            .padding(.horizontal, 20)
        }
    }

    // MARK: - Account Banner

    private var accountBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: isSignedIn && !isSessionIncomplete ? "play.rectangle.fill" : "person.crop.circle.badge.exclamationmark")
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(brandRed.opacity(isSignedIn ? 0.85 : 0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                if isSignedIn && !isSessionIncomplete {
                    Text("YouTube Music 已绑定")
                        .font(.subheadline.weight(.semibold))
                    Text("已直连账号 FEmusic_home、再次聆听与喜欢的音乐")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if isSessionIncomplete {
                    Text("YouTube 会话不完整，请重新登录")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text("缺少 LOGIN_INFO，重新登录后即可同步个人歌单与红心")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("绑定 YouTube Music 账号")
                        .font(.subheadline.weight(.semibold))
                    Text("同步「再次聆听」「快速点播」「喜欢的音乐」与自建歌单")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Button(isSignedIn && !isSessionIncomplete ? "同步歌单" : "去登录") {
                if isSignedIn && !isSessionIncomplete {
                    onSyncAccount()
                } else {
                    onRequestLogin()
                }
            }
            .font(.caption.weight(.bold))
            .foregroundStyle(isSignedIn && !isSessionIncomplete ? brandRed : .white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(isSignedIn && !isSessionIncomplete ? brandRed.opacity(0.16) : brandRed, in: Capsule())
        }
        .padding(12)
        .liquidGlassCard(cornerRadius: 16)
        .padding(.horizontal, 20)
    }

    // MARK: - Listen Again 3×2 Grid

    private var listenAgainSection: some View {
        let cols = [
            GridItem(.flexible(), spacing: 10),
            GridItem(.flexible(), spacing: 10),
            GridItem(.flexible(), spacing: 10)
        ]

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(isSignedIn ? "来自你的收听记录" : "本地常听")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("再次聆听")
                        .font(.title3.bold())
                }
                Spacer()
                Button("全部播放") {
                    if let first = listenAgainPool.first {
                        Task { await player.play(track: first, in: listenAgainPool) }
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
            }
            .padding(.horizontal, 20)

            LazyVGrid(columns: cols, spacing: 12) {
                ForEach(listenAgainPool) { track in
                    Button {
                        Task { await player.play(track: track, in: listenAgainPool) }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            ZStack(alignment: .bottomTrailing) {
                                FlexibleArtworkView(url: track.artworkURL, cornerRadius: 10)
                                    .aspectRatio(1, contentMode: .fit)
                                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6))
                                Image(systemName: "play.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.white.opacity(0.92))
                                    .shadow(radius: 4)
                                    .padding(6)
                            }
                            Text(track.displayTitle)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(player.currentTrack?.id == track.id ? brandRed : .primary)
                                .lineLimit(1)
                            Text(track.displayArtist)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(ScalePressButtonStyle())
                }
            }
            .padding(.horizontal, 20)
        }
    }

    // MARK: - Quick Picks 4-Row Horizontal Pager

    private var quickPicksSection: some View {
        let tracks = quickPicksTracks
        let columns = stride(from: 0, to: min(tracks.count, 20), by: 4).map { idx in
            Array(tracks[idx..<min(idx + 4, tracks.count)])
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(selectedMood == .all ? "从歌曲开始播放电台" : "情绪电台 · \(selectedMood.rawValue)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text("快速点播")
                            .font(.title3.bold())
                        if isLoadingMood {
                            ProgressView().controlSize(.mini).tint(.white)
                        }
                    }
                }
                Spacer()
                Button("全部播放") {
                    if let first = tracks.first {
                        Task { await player.play(track: first, in: tracks) }
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, col in
                        VStack(spacing: 10) {
                            ForEach(col) { track in
                                HStack(spacing: 10) {
                                    Button {
                                        Task { await player.play(track: track, in: tracks) }
                                    } label: {
                                        HStack(spacing: 10) {
                                            ArtworkView(url: track.artworkURL, size: 46, cornerRadius: 6)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(track.displayTitle)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(player.currentTrack?.id == track.id ? brandRed : .primary)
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
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 40, height: 40)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .frame(width: 316)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - Circular Artists Shelf (原版圆形艺人卡)

    private var youtubeArtistsShelf: some View {
        let allTracks = feed.dailyTracks + feed.secondaryTracks
        return VStack(alignment: .leading, spacing: 12) {
            Text("你喜爱的艺人")
                .font(.title3.bold())
                .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(feed.topArtists.prefix(10), id: \.self) { artist in
                        let avatar = allTracks.first { $0.displayArtist.localizedCaseInsensitiveContains(artist) }?.artworkURL
                        NavigationLink {
                            ArtistDetailView(artistName: artist)
                        } label: {
                            VStack(spacing: 8) {
                                ArtworkView(url: avatar, size: 108, cornerRadius: 54)
                                    .clipShape(Circle())
                                    .overlay(Circle().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6))
                                Text(TextDisplayConverter.display(artist))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .frame(width: 108)
                            }
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    // MARK: - Curated / Mixed For You Shelves

    private func youtubeShelfSection(title: String, cards: [NativeHomePlaylistCard]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title)
                    .font(.title3.bold())
                Spacer()
                if cards.count > 2 {
                    NavigationLink {
                        PlatformShelfGridView(title: title, cards: cards, accent: brandRed)
                    } label: {
                        Text("更多")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 20)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(cards) { card in
                        NavigationLink {
                            AppleMusicPlaylistDetailView(
                                playlistID: nil,
                                title: card.title,
                                subtitle: card.subtitle,
                                artworkURL: card.artworkURL,
                                initialTracks: card.tracks,
                                accentTint: brandRed
                            )
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ArtworkView(url: card.artworkURL, size: 142, cornerRadius: 12)
                                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6))
                                Text(TextDisplayConverter.display(card.title))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text(card.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 142, alignment: .leading)
                        }
                        .buttonStyle(ScalePressButtonStyle())
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }
}
