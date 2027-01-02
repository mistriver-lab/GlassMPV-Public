import SwiftUI
import UIKit

public struct BookCoverView: View {
    public let urlString: String
    public let title: String
    public var width: CGFloat?
    public var height: CGFloat?
    public var score: String = ""
    public var progress: Double? = nil
    public var cornerRadius: CGFloat = 10

    @State private var loadedImage: UIImage?

    public init(
        urlString: String,
        title: String,
        width: CGFloat? = 78,
        height: CGFloat? = 106,
        score: String = "",
        progress: Double? = nil,
        cornerRadius: CGFloat = 10
    ) {
        self.urlString = urlString
        self.title = title
        self.width = width
        self.height = height
        self.score = score
        self.progress = progress
        self.cornerRadius = cornerRadius
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let key = CoverImageCache.cacheKey(for: trimmed)
            self._loadedImage = State(initialValue: CoverMemoryCache.shared.image(forKey: key))
        } else {
            self._loadedImage = State(initialValue: nil)
        }
    }

    public var body: some View {
        coverCore
            .modifier(CoverFrameModifier(width: width, height: height))
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.6)
            )
            .shadow(color: Color.black.opacity(0.14), radius: 6, x: 0, y: 3)
            .task(id: urlString) {
                await loadCoverImageIfNeeded()
            }
    }

    private var coverCore: some View {
        GeometryReader { geo in
            ZStack(alignment: .topTrailing) {
                Group {
                    if let loadedImage {
                        Image(uiImage: loadedImage)
                            .resizable()
                            .scaledToFill()
                    } else {
                        placeholderView
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()

                // 精装书脊折痕光影（左侧微高光 + 暗槽）
                HStack(spacing: 0) {
                    LinearGradient(
                        colors: [.white.opacity(0.24), .clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 3)
                    Rectangle()
                        .fill(Color.black.opacity(0.14))
                        .frame(width: 1)
                    Spacer()
                }
                .allowsHitTesting(false)

                if let badge = Self.formattedScoreBadge(score) {
                    Text(badge)
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2)
                        .background(
                            LinearGradient(
                                colors: [Color(red: 0.96, green: 0.42, blue: 0.16), Color(red: 0.88, green: 0.28, blue: 0.16)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .padding(5)
                }

                if let progress, progress > 0.005 {
                    VStack {
                        Spacer()
                        GeometryReader { barGeo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.black.opacity(0.32))
                                Capsule()
                                    .fill(GlassReadPalette.accent)
                                    .frame(width: max(4, barGeo.size.width * min(1, max(0, progress))))
                            }
                        }
                        .frame(height: 3.5)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 5)
                    }
                }
            }
        }
    }

    /// Formats heterogeneous bookstore score/popularity strings cleanly so badges never overflow covers
    /// (e.g. "9.5" -> "9.5分", "55万热度" -> "55万热度", "分类完本榜第3名" -> "TOP3").
    public nonisolated static func formattedScoreBadge(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "0", trimmed != "0.0", trimmed != "0.0分" else {
            return nil
        }
        if let rankMatch = trimmed.range(of: #"第(\d+)名"#, options: .regularExpression) {
            let digits = trimmed[rankMatch].filter(\.isNumber)
            if !digits.isEmpty {
                return "TOP\(digits)"
            }
        }
        if Double(trimmed) != nil {
            return "\(trimmed)分"
        }
        if trimmed.hasSuffix("分") || trimmed.contains("热度") || trimmed.contains("人气") || trimmed.contains("万") {
            return trimmed.count <= 8 ? trimmed : String(trimmed.prefix(8))
        }
        return trimmed.count <= 6 ? trimmed : String(trimmed.prefix(6))
    }

    private func loadCoverImageIfNeeded() async {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            loadedImage = nil
            return
        }
        let key = CoverImageCache.cacheKey(for: trimmed)
        if let memHit = CoverMemoryCache.shared.image(forKey: key) {
            loadedImage = memHit
            return
        }
        let maxEdgePt = max(width ?? 116, height ?? 156)
        let targetPixels = min(480, max(220, maxEdgePt * 3.0))
        if let decoded = await CoverImageCache.shared.loadImage(for: trimmed, maxPixelSize: targetPixels) {
            CoverMemoryCache.shared.store(decoded, forKey: key)
            loadedImage = decoded
        }
    }

    private var placeholderView: some View {
        let hash = abs(title.hashValue)
        let palettes: [(Color, Color)] = [
            (Color(red: 0.30, green: 0.36, blue: 0.48), Color(red: 0.18, green: 0.22, blue: 0.32)),
            (Color(red: 0.48, green: 0.33, blue: 0.28), Color(red: 0.30, green: 0.19, blue: 0.16)),
            (Color(red: 0.24, green: 0.42, blue: 0.38), Color(red: 0.14, green: 0.26, blue: 0.24)),
            (Color(red: 0.42, green: 0.34, blue: 0.46), Color(red: 0.26, green: 0.20, blue: 0.30)),
            (Color(red: 0.50, green: 0.42, blue: 0.28), Color(red: 0.32, green: 0.26, blue: 0.16))
        ]
        let pair = palettes[hash % palettes.count]
        return ZStack {
            LinearGradient(colors: [pair.0, pair.1], startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 6) {
                Image(systemName: "book.closed.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65))
                Text(title)
                    .font(.system(size: 11, weight: .semibold, design: .serif))
                    .foregroundStyle(.white.opacity(0.92))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 8)
            }
        }
    }
}

private struct CoverFrameModifier: ViewModifier {
    let width: CGFloat?
    let height: CGFloat?

    func body(content: Content) -> some View {
        if let width, let height {
            content.frame(width: width, height: height)
        } else {
            content.aspectRatio(0.73, contentMode: .fit)
        }
    }
}
