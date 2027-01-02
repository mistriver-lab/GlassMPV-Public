import PhotosUI
import SwiftUI
import UIKit

// MARK: - Xiaoman Companion Palette, Celebrations, Custom Profile & Export Module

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

enum CompanionCoverStyle: String, CaseIterable, Identifiable, Sendable {
    case off
    case stickerAndFlip
    case vinylCoverReplace

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return String(localized: "仅顶栏徽章")
        case .stickerAndFlip: return String(localized: "贴纸角标 + 翻转纪念卡")
        case .vinylCoverReplace: return String(localized: "黑胶合拍替换封面")
        }
    }

    var shortLabel: String {
        switch self {
        case .off: return String(localized: "仅徽章")
        case .stickerAndFlip: return String(localized: "贴纸+翻卡")
        case .vinylCoverReplace: return String(localized: "黑胶封面")
        }
    }

    var subtitle: String {
        switch self {
        case .off: return String(localized: "保持纯原版专辑封面，仅在播放页顶部显示节拍头像")
        case .stickerAndFlip: return String(localized: "封面右下角出现拍立得贴纸，轻点互动、翻面查看陪听纪念卡")
        case .vinylCoverReplace: return String(localized: "用小满或你的自定义照片化身黑胶圆标封面，原封面化作背景流光")
        }
    }
}

enum CompanionAccentTheme: String, CaseIterable, Identifiable, Sendable {
    case caramel
    case sakura
    case mint
    case sky
    case violet

    var id: String { rawValue }

    var title: String {
        switch self {
        case .caramel: return String(localized: "焦糖奶油")
        case .sakura: return String(localized: "樱花浅粉")
        case .mint: return String(localized: "海盐薄荷")
        case .sky: return String(localized: "晴空蔚蓝")
        case .violet: return String(localized: "星夜紫韵")
        }
    }

    var color: Color {
        switch self {
        case .caramel: return XiaomanPalette.caramelEar
        case .sakura: return Color(red: 0.94, green: 0.45, blue: 0.62)
        case .mint: return Color(red: 0.24, green: 0.74, blue: 0.64)
        case .sky: return Color(red: 0.29, green: 0.63, blue: 0.95)
        case .violet: return Color(red: 0.62, green: 0.48, blue: 0.92)
        }
    }
}

struct XiaomanMilestoneCountdown: Equatable, Sendable {
    let label: String
    let valueText: String
    let daysRemaining: Int
    let isOngoing: Bool
}

@MainActor
final class XiaomanCompanionStore: ObservableObject {
    static let shared = XiaomanCompanionStore()

    nonisolated static let companionModeEnabledKey = "Xiaoman.companionModeEnabled"
    nonisolated static let badgeEnabledKey = "Xiaoman.companionBadgeEnabled"
    nonisolated static let easterEggsEnabledKey = "Xiaoman.easterEggsEnabled"
    nonisolated static let coverStyleKey = "Xiaoman.coverStyle"
    nonisolated static let accentThemeKey = "Xiaoman.accentTheme"
    nonisolated static let anniversaryDayKey = "Xiaoman.marchAnniversaryDay"
    nonisolated static let customNameKey = "Xiaoman.customName"
    nonisolated static let customNoteKey = "Xiaoman.customNote"
    nonisolated static let dismissedCelebrationKey = "Xiaoman.lastDismissedCelebrationKey"
    nonisolated static let totalTracksKey = "Xiaoman.coListenTotalTracks"
    nonisolated static let trackCountsKey = "Xiaoman.coListenTrackCounts"
    nonisolated static let streakDaysKey = "Xiaoman.coListenStreakDays"
    nonisolated static let lastListenDayKey = "Xiaoman.coListenLastDay"

    /// Master switch: defaults to `false` so other users get a clean universal music player out of the box.
    @Published var companionModeEnabled: Bool {
        didSet { UserDefaults.standard.set(companionModeEnabled, forKey: Self.companionModeEnabledKey) }
    }

    @Published var companionBadgeEnabled: Bool {
        didSet { UserDefaults.standard.set(companionBadgeEnabled, forKey: Self.badgeEnabledKey) }
    }

    @Published var easterEggsEnabled: Bool {
        didSet { UserDefaults.standard.set(easterEggsEnabled, forKey: Self.easterEggsEnabledKey) }
    }

    @Published var coverStyle: CompanionCoverStyle {
        didSet { UserDefaults.standard.set(coverStyle.rawValue, forKey: Self.coverStyleKey) }
    }

    @Published var accentTheme: CompanionAccentTheme {
        didSet { UserDefaults.standard.set(accentTheme.rawValue, forKey: Self.accentThemeKey) }
    }

    /// 0 = whole March birthday month; 1...31 = user-chosen March celebration day.
    @Published var marchAnniversaryDay: Int {
        didSet { UserDefaults.standard.set(marchAnniversaryDay, forKey: Self.anniversaryDayKey) }
    }

    @Published var customName: String {
        didSet { UserDefaults.standard.set(customName, forKey: Self.customNameKey) }
    }

    @Published var customNote: String {
        didSet { UserDefaults.standard.set(customNote, forKey: Self.customNoteKey) }
    }

    @Published private(set) var customAvatarImage: UIImage?
    @Published var activeCelebrationSheet: XiaomanCelebration?
    @Published private(set) var totalTracksListenedTogether: Int
    @Published private(set) var streakDays: Int
    @Published private(set) var trackPlayCounts: [String: Int]

    private init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.companionModeEnabledKey) == nil {
            self.companionModeEnabled = false
        } else {
            self.companionModeEnabled = defaults.bool(forKey: Self.companionModeEnabledKey)
        }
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
        let savedCover = defaults.string(forKey: Self.coverStyleKey).flatMap(CompanionCoverStyle.init(rawValue:))
        self.coverStyle = savedCover ?? .stickerAndFlip
        let savedTheme = defaults.string(forKey: Self.accentThemeKey).flatMap(CompanionAccentTheme.init(rawValue:))
        self.accentTheme = savedTheme ?? .caramel
        self.marchAnniversaryDay = defaults.integer(forKey: Self.anniversaryDayKey)
        self.customName = defaults.string(forKey: Self.customNameKey) ?? ""
        self.customNote = defaults.string(forKey: Self.customNoteKey) ?? ""
        self.customAvatarImage = Self.loadStoredAvatarImage()
        self.totalTracksListenedTogether = defaults.integer(forKey: Self.totalTracksKey)
        self.streakDays = defaults.integer(forKey: Self.streakDaysKey)
        self.trackPlayCounts = (defaults.dictionary(forKey: Self.trackCountsKey) as? [String: Int]) ?? [:]
    }

    var isPlayerBadgeActive: Bool {
        companionModeEnabled && companionBadgeEnabled
    }

    var isCoverParticipationActive: Bool {
        companionModeEnabled && coverStyle != .off
    }

    var themeAccentColor: Color {
        accentTheme.color
    }

    func playCount(for trackID: String) -> Int {
        trackPlayCounts[trackID] ?? 0
    }

    /// Pure milestone & whisper generator for co-listening participation.
    nonisolated static func milestoneMessage(
        shortName: String,
        trackTitle: String,
        totalCount: Int,
        trackCount: Int,
        hour: Int
    ) -> String? {
        if totalCount == 1 {
            return "\(shortName) 开始陪你听第一首歌啦 ♪"
        }
        if [10, 50, 100, 200, 500].contains(totalCount) {
            return "已和 \(shortName) 一起听完第 \(totalCount) 首歌"
        }
        if trackCount == 3 || trackCount == 10 {
            return "「\(trackTitle)」已和 \(shortName) 共听第 \(trackCount) 遍啦"
        }
        if (0...4).contains(hour) && totalCount % 5 == 0 {
            return "夜深啦，\(shortName) 陪你听完这首早点休息呀"
        }
        return nil
    }

    @discardableResult
    func recordTrackStarted(_ track: Track, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard companionModeEnabled else { return nil }
        let defaults = UserDefaults.standard
        totalTracksListenedTogether += 1
        defaults.set(totalTracksListenedTogether, forKey: Self.totalTracksKey)

        let nextTrackCount = (trackPlayCounts[track.id] ?? 0) + 1
        trackPlayCounts[track.id] = nextTrackCount
        if trackPlayCounts.count > 320 {
            trackPlayCounts = Dictionary(uniqueKeysWithValues: Array(trackPlayCounts.suffix(240)))
        }
        defaults.set(trackPlayCounts, forKey: Self.trackCountsKey)

        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.dateFormat = "yyyy-MM-dd"
        let todayKey = formatter.string(from: now)
        let lastDay = defaults.string(forKey: Self.lastListenDayKey)
        if lastDay != todayKey {
            if let lastDay,
               let prevDate = formatter.date(from: lastDay),
               let days = calendar.dateComponents([.day], from: prevDate, to: calendar.startOfDay(for: now)).day,
               days == 1 {
                streakDays = max(1, streakDays + 1)
            } else {
                streakDays = max(1, streakDays == 0 ? 1 : 1)
            }
            defaults.set(streakDays, forKey: Self.streakDaysKey)
            defaults.set(todayKey, forKey: Self.lastListenDayKey)
        }

        let hour = calendar.component(.hour, from: now)
        return Self.milestoneMessage(
            shortName: shortDisplayName,
            trackTitle: track.displayTitle,
            totalCount: totalTracksListenedTogether,
            trackCount: nextTrackCount,
            hour: hour
        )
    }

    func interactiveWhisper(for track: Track?, hour: Int = Calendar.current.component(.hour, from: Date())) -> String {
        let name = shortDisplayName
        if let track {
            let count = playCount(for: track.id)
            if count >= 2 {
                return "「\(track.displayTitle)」我们已一起听第 \(count) 遍啦 ♪"
            }
        }
        if (0...4).contains(hour) {
            return "深夜陪你听歌，\(name) 提醒你早点休息 🌙"
        }
        if !hasCustomProfile {
            return "\(name) 摇着焦糖小耳朵陪你听这首歌 🐾"
        }
        return "\(name) 正在专心陪你听歌 · 点击可翻面看纪念卡"
    }

    func activateCustomCompanionIfNeeded() {
        if !companionModeEnabled {
            companionModeEnabled = true
        }
        if coverStyle == .off {
            coverStyle = .stickerAndFlip
        }
    }

    var isEasterEggActive: Bool {
        companionModeEnabled && easterEggsEnabled
    }

    var displayName: String {
        let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "小满 · Xiaoman" : trimmed
    }

    var shortDisplayName: String {
        let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "小满") : trimmed
    }

    var displayNote: String {
        let trimmed = customNote.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? String(localized: "奶油卷毛与焦糖垂耳，小得盈满，音乐常伴。") : trimmed
    }

    var hasCustomProfile: Bool {
        customAvatarImage != nil
            || !customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !customNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func activateFullXiaomanExperience() {
        companionModeEnabled = true
        companionBadgeEnabled = true
        easterEggsEnabled = true
        AppAppearanceStore.shared.accentPreset = .xiaomanCaramel
        AppIconManager.shared.select(.xiaomanCaramel)
    }

    func resetToXiaomanPreset() {
        clearCustomAvatar()
        customName = ""
        customNote = ""
    }

    @discardableResult
    func saveCustomAvatar(data: Data) -> Bool {
        guard let rawImage = UIImage(data: data) else { return false }
        let square = Self.centerSquareResized(rawImage, side: 512)
        guard let jpeg = square.jpegData(compressionQuality: 0.88) else { return false }
        do {
            let url = Self.customAvatarFileURL()
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try jpeg.write(to: url, options: .atomic)
            customAvatarImage = square
            activateCustomCompanionIfNeeded()
            return true
        } catch {
            return false
        }
    }

    func clearCustomAvatar() {
        let url = Self.customAvatarFileURL()
        try? FileManager.default.removeItem(at: url)
        customAvatarImage = nil
    }

    private static func customAvatarFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("CompanionCard", isDirectory: true)
            .appendingPathComponent("avatar.jpg")
    }

    private static func loadStoredAvatarImage() -> UIImage? {
        let url = customAvatarFileURL()
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    private static func centerSquareResized(_ image: UIImage, side: CGFloat) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
        return renderer.image { _ in
            let w = image.size.width
            let h = image.size.height
            guard w > 0, h > 0 else { return }
            let scale = max(side / w, side / h)
            let drawW = w * scale
            let drawH = h * scale
            let rect = CGRect(
                x: (side - drawW) / 2.0,
                y: (side - drawH) / 2.0,
                width: drawW,
                height: drawH
            )
            image.draw(in: rect)
        }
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

    /// Pure deterministic countdown to the nearest upcoming milestone (March birthday or May 21 Xiaoman solar term).
    nonisolated static func nextMilestoneCountdown(
        from date: Date,
        calendar: Calendar = .current,
        anniversaryDay: Int = 0
    ) -> XiaomanMilestoneCountdown {
        let todayStart = calendar.startOfDay(for: date)
        let comps = calendar.dateComponents([.year, .month, .day], from: todayStart)
        let year = comps.year ?? 2027
        let month = comps.month ?? 1
        let day = comps.day ?? 1

        if month == 5 && day == 21 {
            return XiaomanMilestoneCountdown(
                label: String(localized: "小满节气"),
                valueText: String(localized: "就是今天"),
                daysRemaining: 0,
                isOngoing: true
            )
        }

        if month == 3 {
            if !(1...31).contains(anniversaryDay) {
                return XiaomanMilestoneCountdown(
                    label: String(localized: "三月生日月"),
                    valueText: String(localized: "正在进行"),
                    daysRemaining: 0,
                    isOngoing: true
                )
            } else if day == anniversaryDay {
                return XiaomanMilestoneCountdown(
                    label: String(localized: "3月\(anniversaryDay)日纪念"),
                    valueText: String(localized: "就是今天"),
                    daysRemaining: 0,
                    isOngoing: true
                )
            }
        }

        let targetMarchDay = (1...31).contains(anniversaryDay) ? anniversaryDay : 1
        let marchLabel = (1...31).contains(anniversaryDay)
            ? String(localized: "3月\(anniversaryDay)日")
            : String(localized: "三月生日月")

        let rawCandidates: [(String, Date?)] = [
            (marchLabel, calendar.date(from: DateComponents(year: year, month: 3, day: targetMarchDay))),
            (String(localized: "小满节气"), calendar.date(from: DateComponents(year: year, month: 5, day: 21))),
            (marchLabel, calendar.date(from: DateComponents(year: year + 1, month: 3, day: targetMarchDay))),
        ]
        let candidates: [(label: String, date: Date)] = rawCandidates.compactMap { label, rawDate -> (label: String, date: Date)? in
            guard let rawDate else { return nil }
            return (label: label, date: calendar.startOfDay(for: rawDate))
        }

        let upcoming = candidates
            .filter { $0.date > todayStart }
            .min(by: { $0.date < $1.date })

        if let upcoming {
            let days = max(1, calendar.dateComponents([.day], from: todayStart, to: upcoming.date).day ?? 1)
            return XiaomanMilestoneCountdown(
                label: upcoming.label,
                valueText: String(format: String(localized: "还有 %lld 天"), Int64(days)),
                daysRemaining: days,
                isOngoing: false
            )
        }

        return XiaomanMilestoneCountdown(
            label: String(localized: "小满节气"),
            valueText: String(localized: "5月21日"),
            daysRemaining: 0,
            isOngoing: false
        )
    }

    func checkSeasonalCelebrationIfNeeded(now: Date = Date()) {
        guard isEasterEggActive else { return }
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

    nonisolated static var isCompanionModeEnabledNonisolated: Bool {
        UserDefaults.standard.bool(forKey: companionModeEnabledKey)
    }

    nonisolated static var isEasterEggEnabledNonisolated: Bool {
        guard isCompanionModeEnabledNonisolated else { return false }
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

// MARK: - Shared Companion Avatar Renderer (Custom User Photo or Xiaoman Emblem)

struct CompanionAvatarView: View {
    @ObservedObject private var companion = XiaomanCompanionStore.shared
    var size: CGFloat = 96
    var cornerRadius: CGFloat = 24
    var isCircular: Bool = false

    var body: some View {
        Group {
            if let custom = companion.customAvatarImage {
                Image(uiImage: custom)
                    .resizable()
                    .scaledToFill()
            } else {
                Image("XiaomanEmblem")
                    .resizable()
                    .scaledToFill()
            }
        }
        .frame(width: size, height: size)
        .clipShape(
            isCircular
                ? AnyShape(Circle())
                : AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        )
    }
}

/// Subtle Liquid Glass companion avatar emblem that pulses gently with real-time audio beat envelope.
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
                CompanionAvatarView(size: size, isCircular: true)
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
            .accessibilityLabel(Text("陪听节拍徽章"))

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

// MARK: - High-Res Card Image Exporter & Photo Library Saver

@MainActor
private final class CompanionPhotoSaveBridge: NSObject {
    private var completion: ((Error?) -> Void)?

    func save(_ image: UIImage, completion: @escaping (Error?) -> Void) {
        self.completion = completion
        UIImageWriteToSavedPhotosAlbum(
            image,
            self,
            #selector(handleSave(_:didFinishSavingWithError:contextInfo:)),
            nil
        )
    }

    @objc
    private func handleSave(
        _ image: UIImage,
        didFinishSavingWithError error: NSError?,
        contextInfo: UnsafeRawPointer?
    ) {
        let cb = completion
        completion = nil
        cb?(error)
    }
}

@MainActor
enum CompanionCardExporter {
    private static var activeBridge: CompanionPhotoSaveBridge?

    static func renderImage<V: View>(view: V, width: CGFloat = 360) -> UIImage? {
        let renderer = ImageRenderer(
            content: view
                .frame(width: width)
                .environment(\.colorScheme, .dark)
        )
        renderer.scale = 3.0
        return renderer.uiImage
    }

    static func saveToPhotos(_ image: UIImage) {
        let bridge = CompanionPhotoSaveBridge()
        activeBridge = bridge
        bridge.save(image) { error in
            Task { @MainActor in
                activeBridge = nil
                if let error {
                    GlassToastCenter.shared.show(
                        icon: "exclamationmark.triangle.fill",
                        title: String(localized: "保存相册失败"),
                        subtitle: error.localizedDescription
                    )
                } else {
                    GlassToastCenter.shared.show(
                        icon: "checkmark.circle.fill",
                        title: String(localized: "已保存到相册")
                    )
                }
            }
        }
    }

    static func shareImage(_ image: UIImage, filename: String) {
        guard let png = image.pngData() else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try png.write(to: url, options: .atomic)
            GlassMusicSharePresenter.present(fileURL: url)
        } catch {
            GlassToastCenter.shared.show(
                icon: "exclamationmark.circle.fill",
                title: String(localized: "导出分享图片失败")
            )
        }
    }
}

// MARK: - Interactive Companion Profile Card & Settings Sheet

struct XiaomanProfileCardSheet: View {
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var companion = XiaomanCompanionStore.shared
    @ObservedObject private var appearance = AppAppearanceStore.shared
    @ObservedObject private var iconManager = AppIconManager.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var previewCelebration: XiaomanCelebration?
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var patCount = 0
    @State private var isPatBouncing = false
    @State private var patBubbleText: String?
    @State private var patBubbleDismissTask: Task<Void, Never>?

    private var countdown: XiaomanMilestoneCountdown {
        XiaomanCompanionStore.nextMilestoneCountdown(
            from: Date(),
            anniversaryDay: companion.marchAnniversaryDay
        )
    }

    private var patResponses: [String] {
        if companion.customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return [
                String(localized: "小满摇着尾巴陪你听完这首歌"),
                String(localized: "摸摸焦糖小卷毛，今天也要开心听歌"),
                String(localized: "小得盈满，此刻的旋律刚刚好"),
                String(localized: "耳朵随着鼓点轻轻晃动中 ♪")
            ]
        }
        return [
            String(localized: "\(companion.shortDisplayName) 正在专心陪你听歌 ♪"),
            String(localized: "轻轻摸了摸 \(companion.shortDisplayName)，好心情 +1"),
            String(localized: "愿每一首喜欢的歌都温柔相伴")
        ]
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemGroupedBackground)
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 18) {
                        heroCard

                        desktopIconAndThemeSection

                        companionControlsSection

                        personalizationSection

                        celebrationPreviewSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 32)
                }
                .scrollIndicators(.visible)
            }
            .progressiveTopEdgeFade(.groupedBackground)
            .navigationTitle(companion.hasCustomProfile ? companion.shortDisplayName : String(localized: "陪听名片"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button {
                            exportAndSaveProfileCard()
                        } label: {
                            Label("保存高清名片到相册", systemImage: "square.and.arrow.down")
                        }
                        Button {
                            exportAndShareProfileCard()
                        } label: {
                            Label("分享名片图片", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                    }
                    .accessibilityLabel("分享或保存名片")
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self) {
                        let saved = companion.saveCustomAvatar(data: data)
                        if saved {
                            if !companion.companionModeEnabled {
                                companion.companionModeEnabled = true
                            }
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            GlassToastCenter.shared.show(
                                icon: "photo.badge.checkmark.fill",
                                title: String(localized: "已更新陪听名片头像")
                            )
                        }
                    }
                    selectedPhotoItem = nil
                }
            }
            .sheet(item: $previewCelebration) { event in
                XiaomanCelebrationSheet(celebration: event, isPreview: true) {
                    previewCelebration = nil
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(32)
            }
        }
        .toggleStyle(MonochromeSwitchToggleStyle(activeTint: XiaomanPalette.caramelEar))
    }

    // MARK: - 1. Interactive Dynamic Hero Card

    private var heroCard: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !player.isPlaying || reduceMotion)) { context in
            let snap = AudioSpectrumEngine.shared.sample(
                isPlaying: player.isPlaying,
                time: context.date.timeIntervalSinceReferenceDate
            )
            let beat = CGFloat(min(max(snap.pulse + snap.energy * 0.35, 0), 1))
            let ringScale: CGFloat = (player.isPlaying && !reduceMotion) ? (1.0 + beat * 0.06) : 1.0

            VStack(spacing: 14) {
                ZStack(alignment: .bottomTrailing) {
                    Button {
                        triggerPatInteraction()
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 30, style: .continuous)
                                .stroke(
                                    LinearGradient(
                                        colors: [
                                            XiaomanPalette.creamWhite.opacity(0.65),
                                            XiaomanPalette.caramelEar.opacity(0.85),
                                            XiaomanPalette.wheatGold.opacity(0.65)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: player.isPlaying ? 2.2 : 1.2
                                )
                                .frame(width: 112, height: 112)
                                .scaleEffect(ringScale)
                                .opacity(player.isPlaying ? (0.55 + Double(beat) * 0.45) : 0.35)

                            CompanionAvatarView(size: 102, cornerRadius: 26, isCircular: false)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                                        .strokeBorder(
                                            LinearGradient(
                                                colors: [XiaomanPalette.creamWhite.opacity(0.9), XiaomanPalette.caramelEar],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            ),
                                            lineWidth: 1.4
                                        )
                                )
                                .shadow(color: XiaomanPalette.caramelEar.opacity(0.32), radius: 14, x: 0, y: 6)
                        }
                        .scaleEffect(isPatBouncing ? 1.08 : 1.0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("轻点摸头互动")

                    PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(XiaomanPalette.caramelEar, in: Circle())
                            .overlay(Circle().strokeBorder(Color(.secondarySystemGroupedBackground), lineWidth: 2))
                            .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                    }
                    .offset(x: 4, y: 4)
                    .accessibilityLabel("更换名片头像")
                }

                if let patBubbleText {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.caption2.weight(.bold))
                        Text(patBubbleText)
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(XiaomanPalette.caramelEar)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(XiaomanPalette.caramelEar.opacity(0.14), in: Capsule())
                    .transition(.scale(scale: 0.92).combined(with: .opacity))
                }

                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        Text(companion.displayName)
                            .font(.title3.weight(.bold))
                        if player.isPlaying {
                            NowPlayingBars(
                                isPlaying: true,
                                color: XiaomanPalette.caramelEar,
                                barWidth: 2.2,
                                spacing: 1.6,
                                maxHeight: 11
                            )
                        }
                    }

                    Text(companion.displayNote)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)
                }

                // 3-Column Live Companion Stats & Milestone Countdown
                HStack(spacing: 8) {
                    ProfileMetricChip(
                        label: String(localized: "红心收藏"),
                        value: "\(library.likedTracks.count) 首",
                        tint: XiaomanPalette.caramelEar
                    )
                    ProfileMetricChip(
                        label: String(localized: "最近聆听"),
                        value: "\(library.recentTracks.count) 首",
                        tint: .secondary
                    )
                    ProfileMetricChip(
                        label: countdown.label,
                        value: countdown.valueText,
                        tint: countdown.isOngoing ? XiaomanPalette.wheatGold : XiaomanPalette.caramelEar
                    )
                }
                .padding(.top, 2)

                Text("轻点头像摸头互动 · 点击相机图标可自定义宠物或个人头像")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .padding(.horizontal, 16)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                XiaomanPalette.caramelEar.opacity(0.15),
                                XiaomanPalette.wheatGold.opacity(0.07),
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

    // MARK: - 2. Desktop App Icon & Theme Section

    private var desktopIconAndThemeSection: some View {
        ProfileModuleSection(
            title: String(localized: "桌面图标与主题配色"),
            trailingNote: iconManager.currentOption.title
        ) {
            AppIconPickerStrip(highlightTint: XiaomanPalette.caramelEar)
                .padding(14)

            ProfileRowDivider()

            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    appearance.accentPreset = .xiaomanCaramel
                }
                GlassToastCenter.shared.show(
                    icon: "pawprint.fill",
                    title: String(localized: "已切换至「小满 · 焦糖奶油」强调色")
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
                            .font(.subheadline.weight(.semibold))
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

            if !companion.companionModeEnabled || iconManager.currentOption != .xiaomanCaramel || appearance.accentPreset != .xiaomanCaramel {
                ProfileRowDivider()

                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        companion.activateFullXiaomanExperience()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.subheadline.weight(.bold))
                        Text("一键开启小满全套（专属图标 + 焦糖主题 + 陪听）")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(XiaomanPalette.caramelEar)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 3. Companion Mode & Easter Egg Toggles

    private var companionControlsSection: some View {
        ProfileModuleSection(
            title: String(localized: "陪伴与彩蛋"),
            trailingNote: companion.companionModeEnabled ? String(localized: "已开启") : String(localized: "纯净模式")
        ) {
            Toggle(isOn: $companion.companionModeEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("启用陪听名片与小满模式")
                        .font(.body)
                    Text("关闭后恢复纯净通用音乐播放器，隐藏个人中心入口与头像彩蛋")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(MonochromeSwitchToggleStyle(activeTint: XiaomanPalette.caramelEar))
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if companion.companionModeEnabled {
                ProfileRowDivider()

                // Cover Participation Style Picker (Sticker+Flip / Vinyl Cover Replace / Badge Only)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("专辑封面参与模式")
                            .font(.body)
                        Spacer()
                        Text(companion.coverStyle.shortLabel)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(companion.themeAccentColor)
                    }
                    Picker("专辑封面参与模式", selection: $companion.coverStyle) {
                        ForEach(CompanionCoverStyle.allCases) { style in
                            Text(style.shortLabel).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(companion.coverStyle.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                ProfileRowDivider()

                // Universal third-party custom photo & theme quick entry
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("换成我的照片 / 宠物 / 搭子")
                                .font(.body)
                            Text("上传任意照片，贴纸、黑胶封面、红心彩蛋与海报印章将全部同步替换")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            Label(companion.customAvatarImage == nil ? "上传照片" : "更换照片", systemImage: "photo.badge.plus")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(companion.themeAccentColor.opacity(0.16), in: Capsule())
                                .foregroundStyle(companion.themeAccentColor)
                        }
                        .buttonStyle(.plain)
                    }

                    HStack(spacing: 10) {
                        Text("专属氛围色")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        ForEach(CompanionAccentTheme.allCases) { theme in
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    companion.accentTheme = theme
                                }
                            } label: {
                                Circle()
                                    .fill(theme.color)
                                    .frame(width: 22, height: 22)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(
                                                companion.accentTheme == theme ? Color.primary : Color.clear,
                                                lineWidth: 2
                                            )
                                            .padding(-3)
                                    )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(theme.title)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                ProfileRowDivider()

                // Co-listening milestone stats bar
                HStack(spacing: 10) {
                    ProfileMetricChip(
                        label: "一起听过",
                        value: "\(companion.totalTracksListenedTogether) 首",
                        tint: companion.themeAccentColor
                    )
                    ProfileMetricChip(
                        label: "连续陪伴",
                        value: "\(max(companion.streakDays, companion.totalTracksListenedTogether > 0 ? 1 : 0)) 天",
                        tint: companion.themeAccentColor
                    )
                    ProfileMetricChip(
                        label: "封面玩法",
                        value: companion.coverStyle.shortLabel,
                        tint: companion.themeAccentColor
                    )
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)

                ProfileRowDivider()

                Toggle(isOn: $companion.companionBadgeEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("播放页节拍陪听徽章")
                            .font(.body)
                        Text("在全屏播放页顶部展示圆形头像徽章，随音乐鼓点微微呼吸")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(MonochromeSwitchToggleStyle(activeTint: companion.themeAccentColor))
                .padding(.horizontal, 16)
                .padding(.vertical, 12)

                ProfileRowDivider()

                Toggle(isOn: $companion.easterEggsEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("节日祝福、红心彩蛋与共听里程碑")
                            .font(.body)
                        Text("三月生日月、5 月 21 日小满节气、点赞微粒子及深夜陪伴轻提示")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(MonochromeSwitchToggleStyle(activeTint: companion.themeAccentColor))
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }

    // MARK: - 4. Custom Profile & Anniversary Settings

    private var personalizationSection: some View {
        ProfileModuleSection(title: String(localized: "自定义档案与纪念日")) {
            VStack(alignment: .leading, spacing: 6) {
                Text("名片昵称")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("小满 · Xiaoman", text: $companion.customName)
                    .font(.subheadline)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)

            ProfileRowDivider()

            VStack(alignment: .leading, spacing: 6) {
                Text("专属寄语")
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
            .padding(.vertical, 11)

            ProfileRowDivider()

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
                .tint(XiaomanPalette.caramelEar)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if companion.hasCustomProfile {
                ProfileRowDivider()

                Button(role: .destructive) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        companion.resetToXiaomanPreset()
                    }
                    GlassToastCenter.shared.show(
                        icon: "arrow.counterclockwise",
                        title: String(localized: "已恢复小满默认档案")
                    )
                } label: {
                    HStack {
                        Image(systemName: "arrow.counterclockwise")
                        Text("恢复小满原版头像与文案")
                    }
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - 5. Celebration Postcards Preview & Export

    private var celebrationPreviewSection: some View {
        ProfileModuleSection(title: String(localized: "祝福贺卡预览与导出")) {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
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

                HStack(spacing: 10) {
                    Button {
                        exportAndSaveProfileCard()
                    } label: {
                        Label("保存名片到相册", systemImage: "square.and.arrow.down")
                            .font(.footnote.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                    }
                    .buttonStyle(.bordered)
                    .tint(.secondary)

                    Button {
                        exportAndShareProfileCard()
                    } label: {
                        Label("分享名片图", systemImage: "square.and.arrow.up")
                            .font(.footnote.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                    }
                    .buttonStyle(.bordered)
                    .tint(.secondary)
                }
            }
            .padding(14)
        }
    }

    // MARK: - Helpers

    private func triggerPatInteraction() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        let nextMessage = patResponses[patCount % patResponses.count]
        patCount += 1

        withAnimation(.spring(response: 0.24, dampingFraction: 0.55)) {
            isPatBouncing = true
            patBubbleText = nextMessage
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.72)) {
                isPatBouncing = false
            }
        }
        patBubbleDismissTask?.cancel()
        patBubbleDismissTask = Task {
            try? await Task.sleep(for: .seconds(3.0))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.25)) {
                    patBubbleText = nil
                }
            }
        }
    }

    private var exportableCardView: some View {
        CompanionExportablePostcard(
            avatarImage: companion.customAvatarImage,
            name: companion.displayName,
            note: companion.displayNote,
            likedCount: library.likedTracks.count,
            recentCount: library.recentTracks.count,
            countdown: countdown
        )
    }

    private func exportAndSaveProfileCard() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        guard let image = CompanionCardExporter.renderImage(view: exportableCardView, width: 380) else { return }
        CompanionCardExporter.saveToPhotos(image)
    }

    private func exportAndShareProfileCard() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        guard let image = CompanionCardExporter.renderImage(view: exportableCardView, width: 380) else { return }
        CompanionCardExporter.shareImage(image, filename: "Xiaoman-Companion-Card.png")
    }
}

// MARK: - Exportable High-Res Liquid Glass Companion Postcard

private struct CompanionExportablePostcard: View {
    let avatarImage: UIImage?
    let name: String
    let note: String
    let likedCount: Int
    let recentCount: Int
    let countdown: XiaomanMilestoneCountdown

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                Label("陪听名片", systemImage: "waveform.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(XiaomanPalette.wheatGold)
                Spacer()
                Text(countdown.label + " · " + countdown.valueText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(XiaomanPalette.creamWhite.opacity(0.82))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(XiaomanPalette.wheatGold.opacity(0.16)))
            }

            Group {
                if let avatarImage {
                    Image(uiImage: avatarImage)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image("XiaomanEmblem")
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(width: 116, height: 116)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [XiaomanPalette.creamWhite.opacity(0.9), XiaomanPalette.caramelEar],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.6
                    )
            )
            .shadow(color: XiaomanPalette.caramelEar.opacity(0.45), radius: 18, y: 8)

            VStack(spacing: 6) {
                Text(name)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(XiaomanPalette.creamWhite)
                Text(note)
                    .font(.subheadline)
                    .foregroundStyle(XiaomanPalette.creamWhite.opacity(0.82))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }

            HStack(spacing: 12) {
                exportStatBadge(title: "红心收藏", value: "\(likedCount) 首")
                exportStatBadge(title: "最近聆听", value: "\(recentCount) 首")
            }
            .padding(.top, 2)
        }
        .padding(24)
        .background(
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            XiaomanPalette.espressoDark,
                            Color(red: 0.24, green: 0.16, blue: 0.11),
                            XiaomanPalette.espressoDark
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .strokeBorder(XiaomanPalette.caramelEar.opacity(0.45), lineWidth: 1.2)
        )
        .padding(14)
        .background(Color.black)
    }

    private func exportStatBadge(title: String, value: String) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(XiaomanPalette.creamWhite)
            Text(title)
                .font(.caption2)
                .foregroundStyle(XiaomanPalette.creamWhite.opacity(0.68))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white.opacity(0.08))
        )
    }
}

/// Seasonal / birthday month Liquid Glass celebration modal for Xiaoman (with save & share).
struct XiaomanCelebrationSheet: View {
    let celebration: XiaomanCelebration
    var isPreview: Bool = false
    let onDismiss: () -> Void
    @ObservedObject private var companion = XiaomanCompanionStore.shared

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
                celebrationCardBody

                HStack(spacing: 10) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        if let img = CompanionCardExporter.renderImage(view: exportableCelebrationView, width: 380) {
                            CompanionCardExporter.saveToPhotos(img)
                        }
                    } label: {
                        Label("保存贺卡", systemImage: "square.and.arrow.down")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(XiaomanPalette.creamWhite)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        if let img = CompanionCardExporter.renderImage(view: exportableCelebrationView, width: 380) {
                            CompanionCardExporter.shareImage(img, filename: "Xiaoman-Celebration-\(celebration.storageKey).png")
                        }
                    } label: {
                        Label("分享贺卡", systemImage: "square.and.arrow.up")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(XiaomanPalette.creamWhite)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Capsule().fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 28)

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
            }
            .padding(.vertical, 24)
        }
    }

    private var celebrationCardBody: some View {
        VStack(spacing: 16) {
            Text(celebration.badgeText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(XiaomanPalette.wheatGold)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(XiaomanPalette.wheatGold.opacity(0.16)))

            CompanionAvatarView(size: 96, cornerRadius: 24, isCircular: false)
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
        }
    }

    private var exportableCelebrationView: some View {
        celebrationCardBody
            .padding(.vertical, 32)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                XiaomanPalette.espressoDark,
                                Color(red: 0.24, green: 0.16, blue: 0.10),
                                XiaomanPalette.espressoDark
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .strokeBorder(XiaomanPalette.caramelEar.opacity(0.45), lineWidth: 1.2)
            )
            .padding(14)
            .background(Color.black)
    }
}

// MARK: - Interactive Cover Participation (Polaroid Corner Sticker + 3D Flip Keepsake + Vinyl Cover Replace)

struct CompanionCoverParticipationLayer<OriginalCover: View>: View {
    let track: Track?
    let width: CGFloat
    let isPlaying: Bool
    let activeLyricText: String?
    let isCompactLayout: Bool
    let onOpenCompanionSheet: () -> Void
    @ViewBuilder let originalCover: () -> OriginalCover

    @ObservedObject private var companion = XiaomanCompanionStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isFlipped = false
    @State private var whisperText: String?
    @State private var whisperDismissTask: Task<Void, Never>?
    @State private var stickerBouncing = false
    @State private var showOriginalTemporarily = false
    @State private var vinylAccumulatedDegrees: Double = 0
    @State private var vinylSpinResumeDate: Date?

    private var accent: Color { companion.themeAccentColor }

    var body: some View {
        Group {
            if !companion.isCoverParticipationActive || isCompactLayout {
                originalCover()
                    .overlay(alignment: .bottomTrailing) {
                        if companion.isCoverParticipationActive && isCompactLayout {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                onOpenCompanionSheet()
                            } label: {
                                CompanionAvatarView(size: 26, cornerRadius: 13, isCircular: true)
                                    .overlay(Circle().strokeBorder(Color.white.opacity(0.88), lineWidth: 1.6))
                                    .shadow(color: .black.opacity(0.32), radius: 5, y: 2)
                            }
                            .buttonStyle(.plain)
                            .padding(6)
                        }
                    }
            } else {
                ZStack {
                    // Front Side (either Original + Polaroid Sticker, or Frameless Luxury Vinyl Cover)
                    Group {
                        if companion.coverStyle == .vinylCoverReplace {
                            if showOriginalTemporarily {
                                originalCoverWithVinylReturnPill
                            } else {
                                vinylReplaceFrontCard
                            }
                        } else {
                            stickerFrontCard
                        }
                    }
                    .opacity(isFlipped ? 0 : 1)
                    .allowsHitTesting(!isFlipped)

                    // Back Side: 3D Flip Co-Listening Keepsake Card
                    keepsakeBackCard
                        .rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
                        .opacity(isFlipped ? 1 : 0)
                        .allowsHitTesting(isFlipped)
                }
                .rotation3DEffect(
                    .degrees(isFlipped ? 180 : 0),
                    axis: (x: 0, y: 1, z: 0),
                    perspective: 0.65
                )
                .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.56, dampingFraction: 0.80), value: isFlipped)
                .overlay(alignment: .top) {
                    if let whisperText, !isFlipped {
                        HStack(spacing: 6) {
                            Image(systemName: "pawprint.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(accent)
                            Text(whisperText)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(accent.opacity(0.45), lineWidth: 0.8))
                        .shadow(color: .black.opacity(0.28), radius: 10, y: 4)
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .onAppear {
                    if isPlaying && !reduceMotion {
                        vinylSpinResumeDate = Date()
                    }
                }
                .onChange(of: isPlaying) { _, playing in
                    let now = Date()
                    if playing && !reduceMotion {
                        vinylSpinResumeDate = now
                    } else if let started = vinylSpinResumeDate {
                        vinylAccumulatedDegrees = (vinylAccumulatedDegrees + now.timeIntervalSince(started) * 14.0)
                            .truncatingRemainder(dividingBy: 360.0)
                        vinylSpinResumeDate = nil
                    }
                }
                .onChange(of: track?.id) { _, _ in
                    isFlipped = false
                    showOriginalTemporarily = false
                    whisperText = nil
                }
                .onDisappear {
                    whisperDismissTask?.cancel()
                    if let started = vinylSpinResumeDate {
                        vinylAccumulatedDegrees = (vinylAccumulatedDegrees + Date().timeIntervalSince(started) * 14.0)
                            .truncatingRemainder(dividingBy: 360.0)
                        vinylSpinResumeDate = nil
                    }
                }
            }
        }
    }

    private func currentVinylAngle(at date: Date) -> Double {
        guard isPlaying, !reduceMotion, let started = vinylSpinResumeDate else {
            return vinylAccumulatedDegrees
        }
        return (vinylAccumulatedDegrees + max(0, date.timeIntervalSince(started)) * 14.0)
            .truncatingRemainder(dividingBy: 360.0)
    }

    private var originalCoverWithVinylReturnPill: some View {
        originalCover()
            .overlay(alignment: .bottomTrailing) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                        showOriginalTemporarily = false
                    }
                } label: {
                    Label("黑胶", systemImage: "opticaldisc")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.20), lineWidth: 0.6))
                        .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
                }
                .buttonStyle(.plain)
                .padding(10)
            }
    }

    private var stickerFrontCard: some View {
        originalCover()
            .overlay(alignment: .bottomTrailing) {
                Button {
                    handleStickerTap()
                } label: {
                    let stickerSide = min(max(width * 0.19, 44), 60)
                    VStack(spacing: 2) {
                        CompanionAvatarView(size: stickerSide, cornerRadius: 8, isCircular: false)
                        Text(companion.shortDisplayName)
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(Color.black.opacity(0.74))
                            .lineLimit(1)
                            .frame(maxWidth: stickerSide)
                    }
                    .padding(4)
                    .padding(.bottom, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(XiaomanPalette.creamWhite.opacity(0.96))
                            .shadow(color: .black.opacity(0.32), radius: 8, y: 4)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(accent.opacity(0.50), lineWidth: 1)
                    )
                    .rotationEffect(.degrees(stickerBouncing ? -10 : -5))
                    .scaleEffect(stickerBouncing ? 1.09 : (isPlaying ? 1.02 : 0.98))
                    .animation(.spring(response: 0.30, dampingFraction: 0.58), value: stickerBouncing)
                }
                .buttonStyle(.plain)
                .padding(10)
                .accessibilityLabel("与 \(companion.shortDisplayName) 互动或翻转纪念卡")
            }
    }

    /// Frameless floating audiophile picture-disc vinyl floating cleanly over the player's fluid backdrop:
    /// - No boxy dark square wrapper and no center spindle dot obscuring Xiaoman's portrait
    /// - Precision concentric vinyl micro-grooves + stationary studio specular sheen + smooth 33 RPM spin
    private var vinylReplaceFrontCard: some View {
        let discSize = width * 0.90
        let labelSize = discSize * 0.48
        let spinPaused = !isPlaying || reduceMotion || isFlipped

        return ZStack {
            // Soft ambient warm glow halo separating the obsidian vinyl from the fluid player backdrop
            Circle()
                .fill(
                    RadialGradient(
                        colors: [accent.opacity(0.24), Color.black.opacity(0.18), .clear],
                        center: .center,
                        startRadius: discSize * 0.28,
                        endRadius: discSize * 0.58
                    )
                )
                .frame(width: width, height: width)
                .allowsHitTesting(false)

            // Rotating pressed vinyl body + collector center medallion
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: spinPaused)) { timeline in
                let angle = currentVinylAngle(at: timeline.date)
                ZStack {
                    // Satin obsidian vinyl substrate + concentric pressed micro-grooves
                    ZStack {
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [
                                        Color(white: 0.14),
                                        Color(white: 0.05),
                                        Color(white: 0.10),
                                        Color(white: 0.04),
                                        Color(white: 0.08)
                                    ],
                                    center: .center,
                                    startRadius: labelSize * 0.48,
                                    endRadius: discSize * 0.50
                                )
                            )

                        Canvas { ctx, size in
                            let center = CGPoint(x: size.width / 2, y: size.height / 2)
                            let outerR = min(size.width, size.height) * 0.485
                            let innerR = labelSize * 0.54
                            let grooveCount = 15
                            for i in 0..<grooveCount {
                                let t = CGFloat(i) / CGFloat(max(1, grooveCount - 1))
                                let r = innerR + (outerR - innerR) * t
                                let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                                let isAccentGroove = (i == 0 || i == grooveCount - 1 || i % 4 == 0)
                                let opacity = isAccentGroove ? 0.11 : 0.055
                                ctx.stroke(
                                    Path(ellipseIn: rect),
                                    with: .color(Color.white.opacity(opacity)),
                                    lineWidth: isAccentGroove ? 0.75 : 0.45
                                )
                            }
                        }
                    }
                    .frame(width: discSize, height: discSize)
                    .drawingGroup()

                    // Clean circular portrait medallion (zero center hole over Xiaoman's face)
                    ZStack {
                        Circle()
                            .fill(Color.black.opacity(0.65))
                            .frame(width: labelSize + 8, height: labelSize + 8)

                        CompanionAvatarView(size: labelSize, cornerRadius: labelSize / 2, isCircular: true)
                            .overlay(
                                Circle()
                                    .strokeBorder(
                                        LinearGradient(
                                            colors: [
                                                XiaomanPalette.creamWhite.opacity(0.85),
                                                accent.opacity(0.92),
                                                XiaomanPalette.wheatGold.opacity(0.65),
                                                accent.opacity(0.80)
                                            ],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        lineWidth: 2.0
                                    )
                            )
                            .shadow(color: .black.opacity(0.42), radius: 8, y: 3)
                    }
                }
                .rotationEffect(.degrees(angle))
            }
            .frame(width: discSize, height: discSize)
            // Stationary dual-lobe studio light sheen across the vinyl grooves (real turntable optics)
            .overlay {
                Circle()
                    .fill(
                        AngularGradient(
                            stops: [
                                .init(color: .clear, location: 0.00),
                                .init(color: .white.opacity(0.14), location: 0.11),
                                .init(color: .white.opacity(0.03), location: 0.19),
                                .init(color: .clear, location: 0.28),
                                .init(color: .clear, location: 0.50),
                                .init(color: .white.opacity(0.12), location: 0.61),
                                .init(color: .white.opacity(0.02), location: 0.69),
                                .init(color: .clear, location: 0.78),
                                .init(color: .clear, location: 1.00)
                            ],
                            center: .center
                        )
                    )
                    .mask {
                        ZStack {
                            Circle()
                            Circle()
                                .frame(width: labelSize + 8, height: labelSize + 8)
                                .blendMode(.destinationOut)
                        }
                        .compositingGroup()
                    }
                    .allowsHitTesting(false)
            }
            // Crisp beveled metallic outer rim
            .overlay {
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.28),
                                Color.white.opacity(0.06),
                                Color.white.opacity(0.18),
                                Color.white.opacity(0.04)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.0
                    )
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.50), radius: 26, y: 14)
            .contentShape(Circle())
            .onTapGesture {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                isFlipped = true
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("翻转查看 \(companion.shortDisplayName) 陪听纪念卡")
        }
        .frame(width: width, height: width)
        .overlay(alignment: .bottomTrailing) {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                    showOriginalTemporarily = true
                }
            } label: {
                Label("原封面", systemImage: "photo")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.90))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6))
                    .shadow(color: .black.opacity(0.24), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .padding(6)
        }
    }

    private var keepsakeBackCard: some View {
        let trackCount = track.map { max(1, companion.playCount(for: $0.id)) } ?? 1
        return ZStack {
            originalCover()
                .blur(radius: 28)
                .scaleEffect(1.12)
                .overlay(Color.black.opacity(0.58))
                .overlay(
                    RadialGradient(
                        colors: [accent.opacity(0.22), .clear],
                        center: .topLeading,
                        startRadius: 10,
                        endRadius: width * 0.9
                    )
                )

            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    CompanionAvatarView(size: 46, cornerRadius: 23, isCircular: true)
                        .overlay(Circle().strokeBorder(accent, lineWidth: 1.8))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(companion.displayName)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text("共听 \(companion.totalTracksListenedTogether) 首 · 连续 \(max(1, companion.streakDays)) 天")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.74))
                    }
                    Spacer()
                    Text("第 \(trackCount) 遍")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(accent.opacity(0.18), in: Capsule())
                }

                Spacer(minLength: 4)

                VStack(spacing: 5) {
                    if let activeLyricText, !activeLyricText.isEmpty {
                        Text("“\(activeLyricText)”")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(XiaomanPalette.creamWhite)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                    } else if let track {
                        Text("正在和 \(companion.shortDisplayName) 一起听")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.68))
                        Text("《\(track.displayTitle)》")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 10)

                Spacer(minLength: 4)

                HStack(spacing: 8) {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        isFlipped = false
                    } label: {
                        Label("翻回封面", systemImage: "arrow.uturn.backward")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onOpenCompanionSheet()
                    } label: {
                        Label("换我的照片", systemImage: "photo.badge.plus")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.black.opacity(0.88))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(18)
        }
        .frame(width: width, height: width)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.9)
        )
        .shadow(color: .black.opacity(0.42), radius: 22, y: 12)
    }

    private func handleStickerTap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if whisperText != nil {
            // Second tap while whisper bubble is visible flips directly to the keepsake back card!
            whisperDismissTask?.cancel()
            whisperText = nil
            isFlipped = true
            return
        }
        stickerBouncing = true
        withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
            whisperText = companion.interactiveWhisper(for: track)
        }
        Task {
            try? await Task.sleep(for: .milliseconds(260))
            await MainActor.run { stickerBouncing = false }
        }
        whisperDismissTask?.cancel()
        whisperDismissTask = Task {
            try? await Task.sleep(for: .seconds(3.2))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.28)) {
                    whisperText = nil
                }
            }
        }
    }
}

/// Subtle 3-particle floating burst beside the Favorite heart when companion mode is enabled.
struct CompanionHeartBurstOverlay: View {
    let trigger: Int
    let tint: Color

    @State private var animating = false

    var body: some View {
        ZStack {
            if animating {
                Image(systemName: "pawprint.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(tint)
                    .offset(x: -12, y: animating ? -26 : -2)
                    .opacity(animating ? 0 : 1)
                Image(systemName: "music.note")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(XiaomanPalette.wheatGold)
                    .offset(x: 11, y: animating ? -30 : -2)
                    .opacity(animating ? 0 : 1)
                Image(systemName: "sparkle")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .offset(x: 0, y: animating ? -34 : -4)
                    .opacity(animating ? 0 : 1)
            }
        }
        .allowsHitTesting(false)
        .onChange(of: trigger) { _, newVal in
            guard newVal > 0 else { return }
            animating = false
            withAnimation(.easeOut(duration: 0.58)) {
                animating = true
            }
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                await MainActor.run { animating = false }
            }
        }
    }
}

/// Ultra-subtle 14pt circular companion avatar pinned to MiniPlayer artwork when companion mode is enabled.
struct MiniPlayerCompanionMicroBadge: View {
    @ObservedObject private var companion = XiaomanCompanionStore.shared

    var body: some View {
        if companion.companionModeEnabled {
            CompanionAvatarView(size: 15, cornerRadius: 7.5, isCircular: true)
                .overlay(Circle().strokeBorder(companion.themeAccentColor, lineWidth: 1.2))
                .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                .offset(x: 3, y: 3)
                .allowsHitTesting(false)
        }
    }
}

