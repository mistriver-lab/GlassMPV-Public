import Foundation
import Metal
import XCTest
@testable import GlassMPV

final class SuperResAndPlayerSystemTests: XCTestCase {
    func testAnime4KTierBudgetMatrixAcrossPresetsFPSAndThermal() {
        XCTAssertEqual(
            VideoEnhancementPlanner.recommendedAnime4KTier(
                preset: .old4KRestore,
                outputFPS: 24.0,
                thermalState: .nominal,
                isInterpolationEnabled: false
            ),
            .off
        )
        XCTAssertEqual(
            VideoEnhancementPlanner.recommendedAnime4KTier(
                preset: .animeLineArt,
                outputFPS: 24.0,
                thermalState: .nominal,
                isInterpolationEnabled: false
            ),
            .full
        )
        XCTAssertEqual(
            VideoEnhancementPlanner.recommendedAnime4KTier(
                preset: .animeLineArt,
                outputFPS: 48.0,
                thermalState: .nominal,
                isInterpolationEnabled: true
            ),
            .fast
        )
        XCTAssertEqual(
            VideoEnhancementPlanner.recommendedAnime4KTier(
                preset: .animeLineArt,
                outputFPS: 60.0,
                thermalState: .nominal,
                isInterpolationEnabled: true
            ),
            .fast
        )
        XCTAssertEqual(
            VideoEnhancementPlanner.recommendedAnime4KTier(
                preset: .animeLineArt,
                outputFPS: 48.0,
                thermalState: .fair,
                isInterpolationEnabled: true
            ),
            .fast
        )
        XCTAssertEqual(
            VideoEnhancementPlanner.recommendedAnime4KTier(
                preset: .animeLineArt,
                outputFPS: 60.0,
                thermalState: .fair,
                isInterpolationEnabled: true
            ),
            .lite
        )
        XCTAssertEqual(
            VideoEnhancementPlanner.recommendedAnime4KTier(
                preset: .animeLineArt,
                outputFPS: 120.0,
                thermalState: .nominal,
                isInterpolationEnabled: true
            ),
            .lite
        )
        XCTAssertEqual(
            VideoEnhancementPlanner.recommendedAnime4KTier(
                preset: .animeLineArt,
                outputFPS: 24.0,
                thermalState: .serious,
                isInterpolationEnabled: false
            ),
            .lite
        )
    }

    func testExternalPlaybackLinkParserSchemesAndSubtitles() throws {
        let deepLink = try XCTUnwrap(
            URL(string: "glassmpv://play?url=https%3A%2F%2Fexample.com%2Fmovie.mp4&title=%E6%B5%8B%E8%AF%95&seek=125.5")
        )
        XCTAssertEqual(
            ExternalPlaybackLinkParser.parse(deepLink),
            .stream(
                url: try XCTUnwrap(URL(string: "https://example.com/movie.mp4")),
                title: "测试",
                seekSeconds: 125.5
            )
        )

        let invalidScheme = try XCTUnwrap(URL(string: "glassmpv://play?url=ftp://example.com/a.mp4"))
        XCTAssertNil(ExternalPlaybackLinkParser.parse(invalidScheme))

        let localSRT = URL(fileURLWithPath: "/tmp/demo.ass")
        XCTAssertEqual(ExternalPlaybackLinkParser.parse(localSRT), .subtitle(url: localSRT))

        let localMP4 = URL(fileURLWithPath: "/tmp/demo.mp4")
        XCTAssertEqual(ExternalPlaybackLinkParser.parse(localMP4), .media(url: localMP4))
    }

    func testSubtitleMultiEncodingDecodingTraditionalToSimplifiedAndLegacyJSON() throws {
        let sample = "中文简体字幕测试"
        let utf8Data = Data(sample.utf8)
        XCTAssertEqual(SubtitleTextEncodingOption.utf8.decode(utf8Data), sample)
        XCTAssertEqual(SubtitleTextEncodingOption.auto.decode(utf8Data), sample)

        if let gbEnc = SubtitleTextEncodingOption.gb18030.stringEncoding,
           let gbData = sample.data(using: gbEnc) {
            XCTAssertEqual(SubtitleTextEncodingOption.gb18030.decode(gbData), sample)
        }

        let tradSample = "臺灣繁體字幕測試"
        if let big5Enc = SubtitleTextEncodingOption.big5.stringEncoding,
           let big5Data = tradSample.data(using: big5Enc) {
            XCTAssertEqual(SubtitleTextEncodingOption.big5.decode(big5Data), tradSample)
        }

        let simplified = SubtitleTextConverter.toSimplifiedChinese(tradSample)
        XCTAssertEqual(simplified, "台湾繁体字幕测试")

        let legacyJSON = """
        {
          "fontSize": 22,
          "bottomPadding": 24,
          "timeOffsetSeconds": 0.5,
          "backgroundOpacity": 0.0,
          "outlineWidth": 1.6,
          "shadowStrength": 0.85,
          "textOpacity": 0.94,
          "colorPreset": "柔白",
          "fontDesign": "影院黑体",
          "bilingualHierarchy": true,
          "appearancePreset": "影院柔边"
        }
        """
        let decoded = try JSONDecoder().decode(SubtitleStyleSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.fontSize, 22)
        XCTAssertEqual(decoded.preferredEncoding, .auto)
        XCTAssertFalse(decoded.convertTraditionalToSimplified)
    }

    @MainActor
    func testMetalVideoEnhancerLoadsAnime4KPipelines() {
        let enhancer = MetalVideoEnhancer()
        if MTLCreateSystemDefaultDevice() != nil {
            XCTAssertNil(enhancer.shaderInitError)
            XCTAssertNotNil(enhancer.anime4KClampGradPipeline)
            XCTAssertNotNil(enhancer.anime4KThinPipeline)
            XCTAssertNotNil(enhancer.anime4KRefinePipeline)
        }
    }
}
