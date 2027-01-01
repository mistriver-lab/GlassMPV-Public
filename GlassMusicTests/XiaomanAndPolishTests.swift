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
}
