import SwiftUI

/// 播放器统一动效曲线、Reduce Motion 降级与零阴影玻璃封装
enum PlayerMotion {
    static let hud: Animation = .smooth(duration: 0.2)
    static let drawer: Animation = .snappy(duration: 0.24, extraBounce: 0)
    static let feedback: Animation = .easeOut(duration: 0.12)

    static var drawerTransition: AnyTransition {
        .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom))
    }

    static func resolved(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? .linear(duration: 0.01) : animation
    }
}

/// 播放器互斥浮层抽屉（补帧 / 画质音效 / 倍速条 / 右侧总设置抽屉）
enum PlayerDrawer: Equatable, Sendable {
    case frameRate
    case quality
    case speed
    case quickSettings

    static func toggled(current: PlayerDrawer?, target: PlayerDrawer) -> PlayerDrawer? {
        current == target ? nil : target
    }
}

/// 播放器工具栏与底栏胶囊按压反馈样式
struct PlayerChipButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

extension View {
    /// 高帧率直通/增强播放时降级为轻量化半透明描边底，常态使用系统 Liquid Glass
    @ViewBuilder
    func playerGlass<S: InsettableShape>(
        lightweight: Bool,
        in shape: S,
        fillOpacity: Double = 0.55,
        interactive: Bool = false
    ) -> some View {
        if lightweight {
            self
                .background(shape.fill(Color.black.opacity(fillOpacity)))
                .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
        } else {
            self.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        }
    }
}
