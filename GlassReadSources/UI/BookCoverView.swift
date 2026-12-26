import SwiftUI
import UIKit

public struct BookCoverView: View {
    public let urlString: String
    public let title: String
    public var width: CGFloat = 78
    public var height: CGFloat = 106
    public var score: String = ""

    @State private var loadedImage: UIImage?

    public init(
        urlString: String,
        title: String,
        width: CGFloat = 78,
        height: CGFloat = 106,
        score: String = ""
    ) {
        self.urlString = urlString
        self.title = title
        self.width = width
        self.height = height
        self.score = score
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let key = CoverImageCache.cacheKey(for: trimmed)
            self._loadedImage = State(initialValue: CoverMemoryCache.shared.image(forKey: key))
        } else {
            self._loadedImage = State(initialValue: nil)
        }
    }

    public var body: some View {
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
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.black.opacity(0.08), lineWidth: 0.6)
            )
            .shadow(color: .black.opacity(0.12), radius: 4, x: 0, y: 2)

            if !score.isEmpty && score != "0" && score != "0.0" {
                Text(score.contains("分") ? score : "\(score)分")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color(red: 0.96, green: 0.42, blue: 0.16), in: RoundedRectangle(cornerRadius: 5))
                    .padding(4)
            }
        }
        .task(id: urlString) {
            await loadCoverImageIfNeeded()
        }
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
        if let data = await CoverImageCache.shared.loadImageData(for: trimmed),
           let decoded = UIImage(data: data) {
            CoverMemoryCache.shared.store(decoded, forKey: key)
            loadedImage = decoded
        }
    }

    private var placeholderView: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.95, green: 0.91, blue: 0.85),
                    Color(red: 0.88, green: 0.82, blue: 0.74)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 4) {
                Image(systemName: "book.closed.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.primary.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 6)
            }
        }
    }
}
