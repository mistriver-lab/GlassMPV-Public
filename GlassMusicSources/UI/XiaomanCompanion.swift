import SwiftUI
import UIKit

// MARK: - Xiaoman Companion Palette, Celebrations & Easter Egg Module

enum XiaomanPalette {
    /// Cream-white curly fur tone extracted from Xiaoman's coat (#FAF4EA).
    static let creamWhite = Color(red: 0.980, green: 0.957, blue: 0.918)
    /// Signature caramel-apricot wavy ears tone (#C88A55).
    static let caramelEar = Color(red: 0.784, green: 0.541, blue: 0.333)
    /// Warm wheat-gold coat accent (#F4CF47), also echoing the Xiaoman solar term.
    static let wheatGold = Color(red: 0.957, green: 0.812, blue: 0.278)
    /// Deep warm espresso backdrop for high-contrast luminous glass.
    static let espressoDark = Color(red: 0.145, green: 0.106, blue: 0.082)
}

enum XiaomanCelebration: Equatable, Identifiable, Sendable {
    case marchBirthdayMonth(year: Int, customDay: Int?)
    case xiaomanSolarTerm(year: Int)

    var id: String { storageKey }

    var storageKey: String {
        switch self {
        case .marchBirthdayMonth(let year, _):
            return "\(year)-march-birthday"
        case .xiaomanSolarTerm(let year):
            return "\(year)-05-21-xiaoman"
        }
    }

    var badgeText: String {
        switch self {
        case .marchBirthdayMonth:
            return String(localized: "三月生日月", comment: "Xiaoman March birthday month badge")
        case .xiaomanSolarTerm:
            return String(localized: "小满节气 · 5月21日", comment: "Xiaoman solar term badge")
        }
    }

    var title: String {
        switch self {
        case .marchBirthdayMonth:
            return String(localized: "三月快乐，小满生日月", comment: "Xiaoman March birthday greeting title")
        case .xiaomanSolarTerm:
            return String(localized: "小满胜万全，余音常相伴", comment: "Xiaoman solar term greeting title")
        }
    }

    var message: String {
        switch self {
        case .marchBirthdayMonth(_, let customDay):
            if let customDay, (1...31).contains(customDay) {
                return String(
                    format: String(localized: "今天是 3 月 %lld 日，祝奶油卷毛焦糖耳的小满岁岁欢喜、永远开心听歌。", comment: "Xiaoman custom birthday day message"),
                    Int64(customDay)
                )
            }
            return String(localized: "整个三月都是小满的生日月，祝奶油卷毛焦糖耳的小满岁岁欢喜、永远开心听歌。", comment: "Xiaoman March birthday month message")
        case .xiaomanSolarTerm:
            return String(localized: "小得盈满，恰到好处。愿每一首心动的旋律都在耳边温柔回响。", comment: "Xiaoman solar term message")
        }
    }
}

@MainActor
final class XiaomanCompanionStore: ObservableObject {
    static let shared = XiaomanCompanionStore()

    nonisolated static let badgeEnabledKey = "Xiaoman.companionBadgeEnabled"
    nonisolated static let easterEggsEnabledKey = "Xiaoman.easterEggsEnabled"
    nonisolated static let anniversaryDayKey = "Xiaoman.marchAnniversaryDay"
    nonisolated static let customNoteKey = "Xiaoman.customNote"
    nonisolated static let dismissedCelebrationKey = "Xiaoman.lastDismissedCelebrationKey"

    @Published var companionBadgeEnabled: Bool {
        didSet { UserDefaults.standard.set(companionBadgeEnabled, forKey: Self.badgeEnabledKey) }
    }

    @Published var easterEggsEnabled: Bool {
        didSet { UserDefaults.standard.set(easterEggsEnabled, forKey: Self.easterEggsEnabledKey) }
    }

    /// 0 = whole March birthday month; 1...31 = user-chosen March celebration day.
    @Published var marchAnniversaryDay: Int {
        didSet { UserDefaults.standard.set(marchAnniversaryDay, forKey: Self.anniversaryDayKey) }
    }

    @Published var customNote: String {
        didSet { UserDefaults.standard.set(customNote, forKey: Self.customNoteKey) }
    }

    @Published var activeCelebrationSheet: XiaomanCelebration?

    private init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.badgeEnabledKey) == nil {
            self.companionBadgeEnabled = true
        } else {
            self.companionBadgeEnabled = defaults.bool(forKey: Self.badgeEnabledKey)
        }
        if defaults.object(forKey: Self.easterEggsEnabledKey) == nil {
            self.easterEggsEnabled = true
        } else {
            self.easterEggsEnabled = defaults.bool(forKey: Self.easterEggsEnabledKey)
        }
        self.marchAnniversaryDay = defaults.integer(forKey: Self.anniversaryDayKey)
        self.customNote = defaults.string(forKey: Self.customNoteKey) ?? ""
    }

    /// Pure deterministic calendar check for Xiaoman's seasonal/birthday celebrations.
    nonisolated static func celebration(
        for date: Date,
        calendar: Calendar = .current,
        anniversaryDay: Int = 0
    ) -> XiaomanCelebration? {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = comps.year, let month = comps.month, let day = comps.day else {
            return nil
        }
        if month == 5 && day == 21 {
            return .xiaomanSolarTerm(year: year)
        }
        if month == 3 {
            if (1...31).contains(anniversaryDay) {
                return day == anniversaryDay ? .marchBirthdayMonth(year: year, customDay: anniversaryDay) : nil
            }
            return .marchBirthdayMonth(year: year, customDay: nil)
        }
        return nil
    }

    func checkSeasonalCelebrationIfNeeded(now: Date = Date()) {
        guard easterEggsEnabled else { return }
        guard let event = Self.celebration(for: now, anniversaryDay: marchAnniversaryDay) else { return }
        let lastDismissed = UserDefaults.standard.string(forKey: Self.dismissedCelebrationKey)
        guard lastDismissed != event.storageKey else { return }
        activeCelebrationSheet = event
    }

    func dismissCelebration(_ event: XiaomanCelebration) {
        UserDefaults.standard.set(event.storageKey, forKey: Self.dismissedCelebrationKey)
        if activeCelebrationSheet == event {
            activeCelebrationSheet = nil
        }
    }

    nonisolated static var isEasterEggEnabledNonisolated: Bool {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: easterEggsEnabledKey) == nil { return true }
        return defaults.bool(forKey: easterEggsEnabledKey)
    }

    nonisolated static var sleepTimerEndedMessage: String {
        if isEasterEggEnabledNonisolated {
            return String(localized: "晚安，小满陪你听到这里啦", comment: "Sleep timer ended toast with Xiaoman easter egg")
        }
        return String(localized: "睡眠定时已到达，已暂停播放", comment: "Default sleep timer ended toast")
    }
}

/// Subtle Liquid Glass Xiaoman avatar emblem that pulses gently with real-time audio beat envelope.
struct XiaomanBeatBadge: View {
    let isPlaying: Bool
    var size: CGFloat = 26
    var onTap: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !isPlaying || reduceMotion)) { context in
            let snap = AudioSpectrumEngine.shared.sample(
                isPlaying: isPlaying,
                time: context.date.timeIntervalSinceReferenceDate
            )
            let beat = CGFloat(min(max(snap.pulse + snap.energy * 0.4, 0), 1))
            let beatScale: CGFloat = (isPlaying && !reduceMotion) ? (1.0 + beat * 0.09) : 1.0
            let haloOpacity: Double = isPlaying ? (0.40 + Double(beat) * 0.50) : 0.22

            let badge = ZStack {
                Circle()
                    .fill(XiaomanPalette.espressoDark.opacity(0.85))
                    .frame(width: size, height: size)
                Image("XiaomanEmblem")
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                XiaomanPalette.creamWhite.opacity(0.85),
                                XiaomanPalette.caramelEar.opacity(0.9),
                                XiaomanPalette.wheatGold.opacity(0.85)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.2
                    )
                    .frame(width: size, height: size)
            }
            .shadow(color: XiaomanPalette.caramelEar.opacity(haloOpacity), radius: isPlaying ? 7 : 3, x: 0, y: 2)
            .scaleEffect(beatScale)
            .accessibilityLabel(Text("小满陪听徽章"))

            if let onTap {
                Button(action: onTap) {
                    badge
                }
                .buttonStyle(.plain)
            } else {
                badge
            }
        }
    }
}

/// Interactive Xiaoman profile card & companion settings sheet.
struct XiaomanProfileCardSheet: View {
    @ObservedObject private var companion = XiaomanCompanionStore.shared
    @ObservedObject private var appearance = AppAppearanceStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var previewCelebration: XiaomanCelebration?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    heroCard

                    ProfileModuleSection(title: String(localized: "陪伴与彩蛋")) {
                        Toggle(isOn: $companion.companionBadgeEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("播放页小满节拍徽章")
                                    .font(.body)
                                Text("在全屏播放页顶部展示小满徽章，随鼓点微微呼吸")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)

                        ProfileRowDivider()

                        Toggle(isOn: $companion.easterEggsEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("节日祝福与晚安彩蛋")
                                    .font(.body)
                                Text("三月生日月、5 月 21 日小满节气及睡眠定时晚安提示")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)

                        ProfileRowDivider()

                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                appearance.accentPreset = .xiaomanCaramel
                            }
                            GlassToastCenter.shared.show(
                                icon: "pawprint.fill",
                                title: String(localized: "已切换至「小满 · 焦糖奶油」主题")
                            )
                        } label: {
                            HStack(spacing: 12) {
                                Circle()
                                    .fill(
                                        LinearGradient(
                                            colors: [XiaomanPalette.creamWhite, XiaomanPalette.caramelEar, XiaomanPalette.wheatGold],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .frame(width: 24, height: 24)
                                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("应用「小满 · 焦糖奶油」强调色")
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                    Text("提取自小满的奶油卷毛、焦糖垂耳与暖麦黄")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if appearance.accentPreset == .xiaomanCaramel {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(XiaomanPalette.caramelEar)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    ProfileModuleSection(title: String(localized: "三月生日月纪念")) {
                        HStack {
                            Text("三月专属纪念日")
                                .font(.body)
                            Spacer()
                            Picker("三月专属纪念日", selection: $companion.marchAnniversaryDay) {
                                Text("整个三月").tag(0)
                                ForEach(1...31, id: \.self) { day in
                                    Text("3 月 \(day) 日").tag(day)
                                }
                            }
                            .pickerStyle(.menu)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)

                        ProfileRowDivider()

                        VStack(alignment: .leading, spacing: 6) {
                            Text("给小满的寄语")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField(
                                String(localized: "奶油卷毛与焦糖垂耳，小得盈满，音乐常伴。"),
                                text: $companion.customNote,
                                axis: .vertical
                            )
                            .lineLimit(2...4)
                            .font(.subheadline)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }

                    ProfileModuleSection(title: String(localized: "祝福卡片预览")) {
                        HStack(spacing: 12) {
                            Button {
                                previewCelebration = .marchBirthdayMonth(
                                    year: Calendar.current.component(.year, from: Date()),
                                    customDay: companion.marchAnniversaryDay > 0 ? companion.marchAnniversaryDay : nil
                                )
                            } label: {
                                Label("三月生日月", systemImage: "birthday.cake.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                            }
                            .buttonStyle(.bordered)
                            .tint(XiaomanPalette.caramelEar)

                            Button {
                                previewCelebration = .xiaomanSolarTerm(
                                    year: Calendar.current.component(.year, from: Date())
                                )
                            } label: {
                                Label("小满节气", systemImage: "sun.max.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                            }
                            .buttonStyle(.bordered)
                            .tint(XiaomanPalette.caramelEar)
                        }
                        .padding(14)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("小满名片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $previewCelebration) { event in
                XiaomanCelebrationSheet(celebration: event, isPreview: true) {
                    previewCelebration = nil
                }
                .presentationDetents([.medium])
                .presentationCornerRadius(32)
            }
        }
    }

    private var heroCard: some View {
        VStack(spacing: 14) {
            Image("XiaomanEmblem")
                .resizable()
                .scaledToFill()
                .frame(width: 108, height: 108)
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [XiaomanPalette.creamWhite.opacity(0.9), XiaomanPalette.caramelEar],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.5
                        )
                )
                .shadow(color: XiaomanPalette.caramelEar.opacity(0.35), radius: 16, x: 0, y: 8)

            VStack(spacing: 4) {
                Text("小满 · Xiaoman")
                    .font(.title3.weight(.bold))
                Text(companion.customNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                     ? String(localized: "奶油卷毛与焦糖垂耳，小得盈满，音乐常伴。")
                     : companion.customNote)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }

            HStack(spacing: 8) {
                ProfileStatusPill(text: String(localized: "三月生日月"), tint: XiaomanPalette.caramelEar)
                ProfileStatusPill(text: String(localized: "焦糖奶油"), tint: XiaomanPalette.caramelEar)
                ProfileStatusPill(text: String(localized: "小满节气"), tint: .secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .padding(.horizontal, 16)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            XiaomanPalette.caramelEar.opacity(0.14),
                            XiaomanPalette.wheatGold.opacity(0.08),
                            Color(.secondarySystemGroupedBackground)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(XiaomanPalette.caramelEar.opacity(0.28), lineWidth: 0.8)
        )
    }
}

/// Seasonal / birthday month Liquid Glass celebration modal for Xiaoman.
struct XiaomanCelebrationSheet: View {
    let celebration: XiaomanCelebration
    var isPreview: Bool = false
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    XiaomanPalette.espressoDark,
                    Color(red: 0.24, green: 0.16, blue: 0.10),
                    XiaomanPalette.espressoDark
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 18) {
                Text(celebration.badgeText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(XiaomanPalette.wheatGold)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(XiaomanPalette.wheatGold.opacity(0.16)))

                Image("XiaomanEmblem")
                    .resizable()
                    .scaledToFill()
                    .frame(width: 96, height: 96)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(XiaomanPalette.creamWhite.opacity(0.65), lineWidth: 1.2)
                    )
                    .shadow(color: XiaomanPalette.caramelEar.opacity(0.55), radius: 20, x: 0, y: 10)

                Text(celebration.title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(XiaomanPalette.creamWhite)
                    .multilineTextAlignment(.center)

                Text(celebration.message)
                    .font(.subheadline)
                    .foregroundStyle(XiaomanPalette.creamWhite.opacity(0.84))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onDismiss()
                } label: {
                    Text(isPreview ? "收起预览" : "收下祝福，开始听歌")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(XiaomanPalette.espressoDark)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [XiaomanPalette.creamWhite, XiaomanPalette.wheatGold],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                        )
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 28)
                .padding(.top, 6)
            }
            .padding(.vertical, 24)
        }
    }
}
