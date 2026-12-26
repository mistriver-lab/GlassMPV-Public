import SwiftUI

// MARK: - Song Hot Comments Sheet (NetEase Cloud Music)

struct SongCommentItem: Identifiable, Sendable {
    let id: String
    let userName: String
    let avatarURL: URL?
    let content: String
    let likedCount: Int
    let timeText: String
    let location: String?
    let isHot: Bool
}

enum SongCommentsService {
    static func fetchComments(for track: Track) async -> (hot: [SongCommentItem], latest: [SongCommentItem]) {
        guard let songID = await resolveNetEaseSongID(for: track) else {
            return ([], [])
        }
        guard let url = URL(string: "https://music.163.com/api/v1/resource/comments/R_SO_4_\(songID)?limit=20&offset=0") else {
            return ([], [])
        }
        var req = AudioService.request(url: url, timeout: 7)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return ([], [])
            }
            let hotRaw = (json["hotComments"] as? [[String: Any]]) ?? []
            let latestRaw = (json["comments"] as? [[String: Any]]) ?? []
            return (
                hotRaw.compactMap { parseComment($0, isHot: true) },
                latestRaw.compactMap { parseComment($0, isHot: false) }
            )
        } catch {
            return ([], [])
        }
    }

    private static func resolveNetEaseSongID(for track: Track) async -> String? {
        if track.id.hasPrefix("ne:") {
            let raw = String(track.id.dropFirst(3))
            if !raw.isEmpty, raw.allSatisfy(\.isNumber) { return raw }
        }
        let cleanTitle = ArtistNormalizer.toSimplifiedChinese(ArtistNormalizer.cleanTitleForSearch(track.title))
        let artist = ArtistNormalizer.primaryArtist(from: track.artist)
        let query = [cleanTitle, artist].filter { !$0.isEmpty }.joined(separator: " ")
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://music.163.com/api/search/get?s=\(encoded)&type=1&limit=3") else {
            return nil
        }
        var req = AudioService.request(url: url, timeout: 6)
        req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any],
              let songs = result["songs"] as? [[String: Any]],
              let firstID = songs.first?["id"] as? Int else {
            return nil
        }
        return String(firstID)
    }

    private static func parseComment(_ dict: [String: Any], isHot: Bool) -> SongCommentItem? {
        guard let content = dict["content"] as? String, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let id = (dict["commentId"] as? NSNumber)?.stringValue ?? UUID().uuidString
        let user = dict["user"] as? [String: Any]
        let name = (user?["nickname"] as? String) ?? "乐迷"
        let avatarStr = (user?["avatarUrl"] as? String)?.replacingOccurrences(of: "http://", with: "https://")
        let liked = (dict["likedCount"] as? Int) ?? 0
        let timeStr = (dict["timeStr"] as? String) ?? ""
        let ipObj = dict["ipLocation"] as? [String: Any]
        let loc = (ipObj?["location"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return SongCommentItem(
            id: id,
            userName: name,
            avatarURL: avatarStr.flatMap(URL.init(string:)),
            content: content,
            likedCount: liked,
            timeText: timeStr,
            location: loc,
            isHot: isHot
        )
    }
}

struct SongCommentsSheet: View {
    let track: Track
    @Environment(\.dismiss) private var dismiss

    @State private var hotComments: [SongCommentItem] = []
    @State private var latestComments: [SongCommentItem] = []
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("正在加载歌曲热评…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if hotComments.isEmpty && latestComments.isEmpty {
                    ContentUnavailableView(
                        "暂无评论",
                        systemImage: "text.bubble",
                        description: Text("未能从云端匹配到《\(track.displayTitle)》的乐评")
                    )
                } else {
                    List {
                        if !hotComments.isEmpty {
                            Section("精彩热评") {
                                ForEach(hotComments) { item in
                                    commentRow(item)
                                }
                            }
                        }
                        if !latestComments.isEmpty {
                            Section("最新评论") {
                                ForEach(latestComments) { item in
                                    commentRow(item)
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("乐评 · \(track.displayTitle)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task(id: track.id) {
                isLoading = true
                let fetched = await SongCommentsService.fetchComments(for: track)
                hotComments = fetched.hot
                latestComments = fetched.latest
                isLoading = false
            }
        }
    }

    private func commentRow(_ item: SongCommentItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                AsyncImage(url: item.avatarURL) { img in
                    img.resizable().scaledToFill()
                } placeholder: {
                    Circle().fill(Color.secondary.opacity(0.2))
                }
                .frame(width: 30, height: 30)
                .clipShape(Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.userName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if !item.timeText.isEmpty {
                            Text(item.timeText)
                        }
                        if let loc = item.location {
                            Text("IP 属地：\(loc)")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 3) {
                    Image(systemName: "hand.thumbsup.fill")
                        .font(.caption2)
                    Text(formatLikes(item.likedCount))
                        .font(.caption2.monospacedDigit())
                }
                .foregroundStyle(item.isHot ? Color.appleMusicPink : .secondary)
            }

            Text(item.content)
                .font(.subheadline)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
    }

    private func formatLikes(_ count: Int) -> String {
        if count >= 10_000 {
            return String(format: "%.1fw", Double(count) / 10_000.0)
        }
        return "\(count)"
    }
}
