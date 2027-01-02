import Foundation
import UIKit
import XCTest
@testable import GlassMusic

final class XiaomanAndPolishTests: XCTestCase {

    // MARK: - Artwork & Slider Gesture Direction Lock

    func testArtworkPanRejectsThumbArcDownwardPulls() {
        // Slight horizontal drift while pulling down (classic single-hand thumb arc)
        XCTAssertFalse(
            HorizontalArtworkPanOverlay.shouldBeginHorizontalPan(
                velocity: CGPoint(x: 90, y: 65),
                translation: CGPoint(x: 6, y: 8)
            )
        )
        // Low velocity micro-jitter on touch down
        XCTAssertFalse(
            HorizontalArtworkPanOverlay.shouldBeginHorizontalPan(
                velocity: CGPoint(x: 24, y: 5),
                translation: CGPoint(x: 2, y: 1)
            )
        )
        // Noticeable downward displacement even with high horizontal velocity
        XCTAssertFalse(
            HorizontalArtworkPanOverlay.shouldBeginHorizontalPan(
                velocity: CGPoint(x: 220, y: 10),
                translation: CGPoint(x: 18, y: 16)
            )
        )
        // Crisp horizontal swipe left/right to skip track
        XCTAssertTrue(
            HorizontalArtworkPanOverlay.shouldBeginHorizontalPan(
                velocity: CGPoint(x: -240, y: 12),
                translation: CGPoint(x: -18, y: 2)
            )
        )
        XCTAssertTrue(
            HorizontalArtworkPanOverlay.shouldBeginHorizontalPan(
                velocity: CGPoint(x: 180, y: -15),
                translation: CGPoint(x: 16, y: -4)
            )
        )
    }

    func testSliderScrubYieldsToDiagonalDownwardDismiss() {
        XCTAssertFalse(
            HorizontalSliderGestureOverlay.shouldBeginHorizontalScrub(
                velocity: CGPoint(x: 75, y: 70),
                translation: CGPoint(x: 5, y: 6)
            )
        )
        XCTAssertTrue(
            HorizontalSliderGestureOverlay.shouldBeginHorizontalScrub(
                velocity: CGPoint(x: 160, y: 15),
                translation: CGPoint(x: 14, y: 2)
            )
        )
    }

    // MARK: - Diagnostics Privacy & Autoplay Artist Normalization

    func testQQMusicUINMaskingHidesSensitiveDigits() {
        XCTAssertEqual(QQMusicSyncPlugin.maskedUIN("2192093794"), "219***")
        XCTAssertEqual(QQMusicSyncPlugin.maskedUIN("1234"), "123***")
        XCTAssertEqual(QQMusicSyncPlugin.maskedUIN("12"), "***")
        XCTAssertEqual(QQMusicSyncPlugin.maskedUIN(""), "***")
    }

    func testAutoRecommendPrimaryArtistQuerySplitsCollaborations() {
        XCTAssertEqual(AutoRecommendEngine.primaryArtistQuery(from: "Max李玄 / PanT"), "Max李玄")
        XCTAssertEqual(AutoRecommendEngine.primaryArtistQuery(from: "DAISHI DANCE / Cécile Corbel"), "DAISHI DANCE")
        XCTAssertEqual(AutoRecommendEngine.primaryArtistQuery(from: "林俊杰、蔡卓妍"), "林俊杰")
        XCTAssertEqual(AutoRecommendEngine.primaryArtistQuery(from: "Birdy feat. Rhodes"), "Birdy")
        XCTAssertEqual(AutoRecommendEngine.primaryArtistQuery(from: "阿悄"), "阿悄")
    }

    // MARK: - YouTubeStreamAssetLoader Telemetry State

    func testYouTubeLoaderStartsWithoutActiveTransfer() {
        let url = URL(string: "https://rr4---sn-test.googlevideo.com/videoplayback?itag=18")!
        let loader = YouTubeStreamAssetLoader(originURL: url, headers: [:])
        XCTAssertFalse(loader.hasActiveTransfer)
        XCTAssertEqual(loader.transferSummary, "no-resp, rx=0B")
        loader.cancelAll()
    }

    // MARK: - Xiaoman Companion Celebrations & Caramel Theme

    func testXiaomanCelebrationTriggersForMarchBirthdayMonthAndSolarTerm() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        let march10 = calendar.date(from: DateComponents(year: 2027, month: 3, day: 10))!
        XCTAssertEqual(
            XiaomanCompanionStore.celebration(for: march10, calendar: calendar, anniversaryDay: 0),
            .marchBirthdayMonth(year: 2027, customDay: nil)
        )
        // Custom March day restricts trigger to that specific day
        XCTAssertNil(
            XiaomanCompanionStore.celebration(for: march10, calendar: calendar, anniversaryDay: 18)
        )
        let march18 = calendar.date(from: DateComponents(year: 2027, month: 3, day: 18))!
        XCTAssertEqual(
            XiaomanCompanionStore.celebration(for: march18, calendar: calendar, anniversaryDay: 18),
            .marchBirthdayMonth(year: 2027, customDay: 18)
        )

        // May 21 Xiaoman solar term
        let may21 = calendar.date(from: DateComponents(year: 2027, month: 5, day: 21))!
        XCTAssertEqual(
            XiaomanCompanionStore.celebration(for: may21, calendar: calendar, anniversaryDay: 0),
            .xiaomanSolarTerm(year: 2027)
        )

        // Regular day has no celebration
        let oct12 = calendar.date(from: DateComponents(year: 2027, month: 10, day: 12))!
        XCTAssertNil(
            XiaomanCompanionStore.celebration(for: oct12, calendar: calendar, anniversaryDay: 0)
        )
    }

    func testXiaomanCaramelAccentPresetResolvesLightAndDarkTraits() {
        let preset = AppAccentPreset.xiaomanCaramel
        let lightColor = preset.dynamicUIColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        let darkColor = preset.dynamicUIColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        XCTAssertNotEqual(lightColor, darkColor)
        XCTAssertTrue(AppAccentPreset.allCases.contains(.xiaomanCaramel))
    }

    func testMonochromeSafeNativeSwitchTintNeverPaintsPureWhiteInDarkMode() {
        let darkTint = AppAccentPreset.monochrome.safeNativeSwitchOnTintUIColor.resolvedColor(
            with: UITraitCollection(userInterfaceStyle: .dark)
        )
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        XCTAssertTrue(darkTint.getRed(&r, green: &g, blue: &b, alpha: &a))
        XCTAssertFalse(r > 0.95 && g > 0.95 && b > 0.95, "Dark-mode switch tint must never be pure white-on-white")
    }

    func testAppIconOptionsMapUniversalDefaultAndOptionalXiaoman() {
        XCTAssertNil(AppIconOption.classicGlass.alternateIconName)
        XCTAssertEqual(AppIconOption.obsidianGlass.alternateIconName, "AppIcon-Obsidian")
        XCTAssertEqual(AppIconOption.xiaomanCaramel.alternateIconName, "AppIcon-Xiaoman")
        XCTAssertEqual(AppIconOption.from(alternateIconName: nil), .classicGlass)
        XCTAssertEqual(AppIconOption.from(alternateIconName: "AppIcon-Obsidian"), .obsidianGlass)
        XCTAssertEqual(AppIconOption.from(alternateIconName: "AppIcon-Xiaoman"), .xiaomanCaramel)
        XCTAssertEqual(AppIconOption.from(alternateIconName: "appicon-xiaoman.appiconset"), .xiaomanCaramel)
        XCTAssertEqual(AppIconOption.from(alternateIconName: "Unknown"), .classicGlass)
    }

    func testAppIconOptionResolveReconcilesSystemAndPersistedState() {
        // Fresh install: both nil -> default universal icon
        XCTAssertEqual(
            AppIconOption.resolve(systemAlternateIconName: nil, persistedOption: nil),
            .classicGlass
        )
        // Transient iOS nil while user confirmed Xiaoman -> preserves Xiaoman instead of snapping back
        XCTAssertEqual(
            AppIconOption.resolve(systemAlternateIconName: nil, persistedOption: .xiaomanCaramel),
            .xiaomanCaramel
        )
        // Concrete system alternate icon always wins over stale persisted record
        XCTAssertEqual(
            AppIconOption.resolve(systemAlternateIconName: "AppIcon-Obsidian", persistedOption: .xiaomanCaramel),
            .obsidianGlass
        )
        // Explicit return to default persists classicGlass -> resolves cleanly to classicGlass
        XCTAssertEqual(
            AppIconOption.resolve(systemAlternateIconName: nil, persistedOption: .classicGlass),
            .classicGlass
        )
    }

    func testCompanionMilestoneCountdownCalculatesExactDaysAndOngoingState() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        // Feb 20 -> 9 days until March 1 birthday month
        let feb20 = calendar.date(from: DateComponents(year: 2027, month: 2, day: 20))!
        let c1 = XiaomanCompanionStore.nextMilestoneCountdown(from: feb20, calendar: calendar, anniversaryDay: 0)
        XCTAssertFalse(c1.isOngoing)
        XCTAssertEqual(c1.daysRemaining, 9)

        // March 12 (whole March mode) -> ongoing
        let mar12 = calendar.date(from: DateComponents(year: 2027, month: 3, day: 12))!
        let c2 = XiaomanCompanionStore.nextMilestoneCountdown(from: mar12, calendar: calendar, anniversaryDay: 0)
        XCTAssertTrue(c2.isOngoing)
        XCTAssertEqual(c2.daysRemaining, 0)

        // May 11 -> 10 days until May 21 Xiaoman solar term
        let may11 = calendar.date(from: DateComponents(year: 2027, month: 5, day: 11))!
        let c3 = XiaomanCompanionStore.nextMilestoneCountdown(from: may11, calendar: calendar, anniversaryDay: 0)
        XCTAssertFalse(c3.isOngoing)
        XCTAssertEqual(c3.daysRemaining, 10)

        // May 21 -> ongoing today
        let may21 = calendar.date(from: DateComponents(year: 2027, month: 5, day: 21))!
        let c4 = XiaomanCompanionStore.nextMilestoneCountdown(from: may21, calendar: calendar, anniversaryDay: 0)
        XCTAssertTrue(c4.isOngoing)
        XCTAssertEqual(c4.daysRemaining, 0)
    }

    @MainActor
    func testCompanionModeGatesEasterEggsAndCustomProfileResetsCleanly() {
        let defaults = UserDefaults.standard
        let prevMode = defaults.object(forKey: XiaomanCompanionStore.companionModeEnabledKey)
        let prevEggs = defaults.object(forKey: XiaomanCompanionStore.easterEggsEnabledKey)
        defer {
            if let prevMode { defaults.set(prevMode, forKey: XiaomanCompanionStore.companionModeEnabledKey) }
            else { defaults.removeObject(forKey: XiaomanCompanionStore.companionModeEnabledKey) }
            if let prevEggs { defaults.set(prevEggs, forKey: XiaomanCompanionStore.easterEggsEnabledKey) }
            else { defaults.removeObject(forKey: XiaomanCompanionStore.easterEggsEnabledKey) }
        }

        defaults.set(false, forKey: XiaomanCompanionStore.companionModeEnabledKey)
        defaults.set(true, forKey: XiaomanCompanionStore.easterEggsEnabledKey)
        XCTAssertFalse(XiaomanCompanionStore.isCompanionModeEnabledNonisolated)
        XCTAssertFalse(XiaomanCompanionStore.isEasterEggEnabledNonisolated)

        defaults.set(true, forKey: XiaomanCompanionStore.companionModeEnabledKey)
        XCTAssertTrue(XiaomanCompanionStore.isEasterEggEnabledNonisolated)

        let store = XiaomanCompanionStore.shared
        let prevName = store.customName
        let prevNote = store.customNote
        defer {
            store.customName = prevName
            store.customNote = prevNote
        }
        store.customName = "Mochi"
        store.customNote = "Hi-Fi cat"
        XCTAssertEqual(store.displayName, "Mochi")
        XCTAssertEqual(store.displayNote, "Hi-Fi cat")
        XCTAssertTrue(store.hasCustomProfile)

        store.resetToXiaomanPreset()
        XCTAssertEqual(store.displayName, "小满 · Xiaoman")
        XCTAssertFalse(store.hasCustomProfile)
    }

    func testTTMLParsesDuetBackgroundVocalsAndRomanization() {
        let ttml = """
        <tt xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
          <body>
            <div>
              <p begin="00:05.000" end="00:09.000" ttm:agent="v1">
                <span begin="00:05.000" end="00:06.500">Hello </span>
                <span begin="00:06.500" end="00:08.500">world</span>
                <span ttm:role="x-bg"><span begin="00:07.000" end="00:08.500">(echo)</span></span>
                <span ttm:role="x-roman">he-lo wor-ld</span>
                <span ttm:role="x-translation">你好世界</span>
              </p>
              <p begin="00:10.000" end="00:14.000" ttm:agent="v2">
                <span begin="00:10.000" end="00:13.000">Answer back</span>
              </p>
            </div>
          </body>
        </tt>
        """
        let lines = LyricParser.parseTTML(ttml)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].text, "Hello world")
        XCTAssertEqual(lines[0].backgroundText, "(echo)")
        XCTAssertEqual(lines[0].romanization, "he-lo wor-ld")
        XCTAssertEqual(lines[0].translation, "你好世界")
        XCTAssertFalse(lines[0].isDuetRight)
        XCTAssertTrue(lines[1].isDuetRight)
    }

    func testStripMetadataCreditsRemovesOpeningCreditsAndPreservesLyrics() {
        let lines = [
            LyricLine(index: 0, time: 0.5, text: "作词：方文山"),
            LyricLine(index: 1, time: 1.5, text: "作曲：周杰伦"),
            LyricLine(index: 2, time: 2.5, text: "编曲：林迈可"),
            LyricLine(index: 3, time: 14.0, text: "窗外的麻雀在电线杆上多嘴"),
            LyricLine(index: 4, time: 19.0, text: "你说这一句很有夏天的感觉"),
        ]
        let cleaned = LyricParser.stripMetadataCredits(lines)
        XCTAssertEqual(cleaned.count, 2)
        XCTAssertEqual(cleaned[0].index, 0)
        XCTAssertEqual(cleaned[0].text, "窗外的麻雀在电线杆上多嘴")
        XCTAssertEqual(cleaned[1].index, 1)
    }

    func testArtworkDetailPaletteAdaptsToBrightAndDarkCovers() {
        let bright = ArtworkDetailPalette.fromAverageRGB(r: 0.92, g: 0.88, b: 0.82)
        XCTAssertFalse(bright.isDark)
        XCTAssertGreaterThan(bright.red, 0.8)

        let dark = ArtworkDetailPalette.fromAverageRGB(r: 0.12, g: 0.18, b: 0.30)
        XCTAssertTrue(dark.isDark)
        XCTAssertLessThan(dark.red, 0.2)
    }

    func testProgressiveEdgeCurveIsMonotonicallyDecreasingAndZeroAtBottom() {
        for isDark in [true, false] {
            let stops = ProgressiveEdgeCurve.scrimStops(isDark: isDark)
            XCTAssertGreaterThanOrEqual(stops.count, 5)
            XCTAssertEqual(stops.first?.location, 0.0)
            XCTAssertEqual(stops.last?.location, 1.0)
            XCTAssertEqual(stops.last?.opacity, 0.0)
            for idx in 1..<stops.count {
                XCTAssertGreaterThan(stops[idx].location, stops[idx - 1].location)
                XCTAssertLessThan(stops[idx].opacity, stops[idx - 1].opacity)
            }
        }
        let veilH = ProgressiveEdgeCurve.resolvedTopVeilHeight(
            safeAreaTop: 103,
            hardwareStatusBarTop: 59,
            extraTail: 22,
            includesNavBarInSafeArea: true
        )
        XCTAssertEqual(veilH, 125, accuracy: 0.1)
    }

    func testLyricsQualityScoreAndCrossSourceTranslationEnrichment() {
        let wordTimedNoTrans = LyricsService.Result(
            lines: (0..<10).map { i in
                LyricLine(
                    index: i,
                    time: Double(i * 15 + 10),
                    text: "Line \(i)",
                    words: [LyricWord(startTime: Double(i * 15 + 10), duration: 2.0, text: "Line \(i)")]
                )
            },
            isSynced: true,
            sourceName: "AMLL-TTML",
            hasTranslation: false,
            sourceDuration: 210
        )
        let plainTransDonor = LyricsService.Result(
            lines: (0..<10).map { i in
                LyricLine(index: i, time: Double(i * 15 + 10), text: "Line \(i)", translation: "译文 \(i)")
            },
            isSynced: true,
            sourceName: "网易云",
            hasTranslation: true,
            sourceDuration: 211
        )
        let badDuration = LyricsService.Result(
            lines: (0..<10).map { i in
                LyricLine(index: i, time: Double(i * 25 + 10), text: "Line \(i)")
            },
            isSynced: true,
            sourceName: "QQ音乐",
            hasTranslation: false,
            sourceDuration: 260
        )

        let winner = LyricsService.selectBestAndEnrich(
            candidates: [badDuration, plainTransDonor, wordTimedNoTrans],
            expectedDuration: 210,
            prefersTranslation: true
        )
        XCTAssertNotNil(winner)
        XCTAssertTrue(winner?.hasWordTiming == true)
        XCTAssertTrue(winner?.hasTranslation == true)
        XCTAssertTrue(winner?.sourceName.contains("翻译") == true)
    }

    func testCompanionMilestoneAndCoverParticipationDefaults() {
        XCTAssertEqual(
            XiaomanCompanionStore.milestoneMessage(shortName: "小满", trackTitle: "爱你", totalCount: 1, trackCount: 1, hour: 14),
            "小满 开始陪你听第一首歌啦 ♪"
        )
        XCTAssertEqual(
            XiaomanCompanionStore.milestoneMessage(shortName: "小满", trackTitle: "爱你", totalCount: 12, trackCount: 3, hour: 14),
            "「爱你」已和 小满 共听第 3 遍啦"
        )
        XCTAssertNotNil(
            XiaomanCompanionStore.milestoneMessage(shortName: "Mochi", trackTitle: "Night", totalCount: 15, trackCount: 1, hour: 1)
        )
    }
}
