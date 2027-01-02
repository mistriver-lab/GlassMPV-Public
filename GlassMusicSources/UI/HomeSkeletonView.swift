import SwiftUI

/// 首页骨架屏：加载期间替代转圈，保持与真实货架一致的版式，避免内容跳动。
struct HomeSkeletonView: View {
    var rows: Int = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(0.08))
                .frame(height: 44)
                .padding(.horizontal, 20)
            ForEach(0..<rows, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 12) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.10))
                        .frame(width: 140, height: 20)
                        .padding(.horizontal, 20)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(0..<4, id: \.self) { _ in
                                VStack(alignment: .leading, spacing: 6) {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(Color.primary.opacity(0.08))
                                        .frame(width: 152, height: 152)
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(Color.primary.opacity(0.10))
                                        .frame(width: 110, height: 12)
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(Color.primary.opacity(0.06))
                                        .frame(width: 80, height: 10)
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                    .scrollDisabled(true)
                }
            }
        }
        .redacted(reason: .placeholder)
        .accessibilityLabel("正在加载")
    }
}

/// 货架分类胶囊（对标 YouTube Music 心情 chips / QQ 歌单广场标签）。
struct HomeChipBar: View {
    let options: [String]
    @Binding var selection: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options, id: \.self) { option in
                    let isSel = selection == option
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                            selection = option
                        }
                    } label: {
                        Text(option)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSel ? Color.contrastOnAccent : Color.primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .liquidGlassCapsule(selected: isSel)
                    }
                    .buttonStyle(ScalePressButtonStyle(scale: 0.94))
                }
            }
            .padding(.horizontal, 20)
        }
    }
}
