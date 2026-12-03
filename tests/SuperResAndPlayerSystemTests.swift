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
            .full
        )
        XCTAssertEqual(
            VideoEnhancementPlanner.recommendedAnime4KTier(
                preset: .animeLineArt,
                outputFPS: 60.0,
                thermalState: .nominal,
                isInterpolationEnabled: true
            ),
            .full
        )
        XCTAssertEqual(
            VideoEnhancementPlanner.recommendedAnime4KTier(
                preset: .animeLineArt,
                outputFPS: 48.0,
                thermalState: .fair,
                isInterpolationEnabled: true
            ),
            .full
        )
        XCTAssertEqual(
            VideoEnhancementPlanner.recommendedAnime4KTier(
                preset: .animeLineArt,
                outputFPS: 60.0,
                thermalState: .fair,
                isInterpolationEnabled: true
            ),
            .full
        )
        XCTAssertEqual(
            VideoEnhancementPlanner.recommendedAnime4KTier(
                preset: .animeLineArt,
                outputFPS: 120.0,
                thermalState: .nominal,
                isInterpolationEnabled: true
            ),
            .fast
        )
        XCTAssertEqual(
            VideoEnhancementPlanner.recommendedAnime4KTier(
                preset: .animeLineArt,
                outputFPS: 24.0,
                thermalState: .serious,
                isInterpolationEnabled: false
            ),
            .full
        )
    }

    func testExtendedSubtitleFormatsAndASSVectorDrawingFilter() {
        XCTAssertTrue(CloudMediaItem.supportedSubtitleExtensions.contains("sup"))
        XCTAssertTrue(CloudMediaItem.supportedSubtitleExtensions.contains("sub"))
        XCTAssertTrue(CloudMediaItem.supportedSubtitleExtensions.contains("smi"))
        XCTAssertTrue(CloudMediaItem.supportedSubtitleExtensions.contains("lrc"))

        let assWithDrawing = """
        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:00:01.00,0:00:04.00,Sign,,0,0,0,,{\\p1}m 0 0 l 1920 0 1920 1080 0 1080{\\p0}
        Dialogue: 0,0:00:01.00,0:00:04.00,Default,,0,0,0,,{\\pos(960,900)}没牙仔\\NToothless
        """
        let assCues = SubtitleParser.parse(text: assWithDrawing, fileExtension: "ass")
        XCTAssertEqual(assCues.count, 1)
        XCTAssertEqual(assCues[0].text, "没牙仔\nToothless")

        let microDVD = "{24}{72}第一句|第二句"
        let subCues = SubtitleParser.parse(text: microDVD, fileExtension: "sub")
        XCTAssertEqual(subCues.count, 1)
        XCTAssertEqual(subCues[0].text, "第一句\n第二句")

        let lrc = "[00:02.00]龙之秘境\n[00:05.50]Hidden World"
        let lrcCues = SubtitleParser.parse(text: lrc, fileExtension: "lrc")
        XCTAssertEqual(lrcCues.count, 2)
        XCTAssertEqual(lrcCues[0].text, "龙之秘境")

        let smi = "<SAMI><BODY><SYNC Start=1000><P>欢迎来到博克岛</P><SYNC Start=3500><P>&nbsp;</P></BODY></SAMI>"
        let smiCues = SubtitleParser.parse(text: smi, fileExtension: "smi")
        XCTAssertEqual(smiCues.count, 1)
        XCTAssertEqual(smiCues[0].text, "欢迎来到博克岛")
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

    func testResolutionChainSummaryAndModeBadgeReflectActualUpscalers() {
        XCTAssertEqual(
            PlaybackHUDMetrics.resolveResolutionModeBadge(
                isInterpolationEnabled: true,
                backendLabel: "ANE神经·LowLatency 1920×816",
                qualityPipelineLabel: "MetalFX+Anime4K-Full 1920×816→2796×1188·EDR"
            ),
            "降采→MetalFX+Anime4K"
        )
        XCTAssertEqual(
            PlaybackHUDMetrics.resolveResolutionModeBadge(
                isInterpolationEnabled: true,
                backendLabel: "ANE神经·LowLatency 1280×544+VTSR 1920×816",
                qualityPipelineLabel: "原画直绘 1920×816·EDR"
            ),
            "降采→VTSR"
        )
        XCTAssertEqual(
            PlaybackHUDMetrics.resolveResolutionModeBadge(
                isInterpolationEnabled: true,
                backendLabel: "ANE神经·LowLatency 1920×816",
                qualityPipelineLabel: "关闭"
            ),
            "降采→未超分"
        )

        XCTAssertEqual(
            PlaybackHUDMetrics.resolveResolutionChainSummary(
                sourceWidth: 3840,
                sourceHeight: 1632,
                isInterpolationEnabled: true,
                backendLabel: "ANE神经·LowLatency 1920×816",
                qualityPipelineLabel: "MetalFX+Anime4K-Full 1920×816→2796×1188·EDR"
            ),
            "原片 3840×1632 → 降采 1920×816(ANE) → MetalFX+Anime4K-Full 2796×1188·EDR"
        )
        XCTAssertEqual(
            PlaybackHUDMetrics.resolveResolutionChainSummary(
                sourceWidth: 3840,
                sourceHeight: 1632,
                isInterpolationEnabled: true,
                backendLabel: "ANE神经·LowLatency 1280×544+VTSR 1920×816",
                qualityPipelineLabel: "原画高刷·MetalFX HDR 1920×816→2796×1188·EDR"
            ),
            "原片 3840×1632 → 降采 1280×544(ANE) → Apple VTSR 1920×816 → MetalFX 2796×1188·EDR"
        )
        XCTAssertEqual(
            PlaybackHUDMetrics.resolveResolutionChainSummary(
                sourceWidth: 3840,
                sourceHeight: 1632,
                isInterpolationEnabled: true,
                backendLabel: "ANE神经·LowLatency 1920×816",
                qualityPipelineLabel: "关闭"
            ),
            "原片 3840×1632 → 降采 1920×816(ANE) → 未超分直绘 1920×816"
        )
        XCTAssertEqual(
            PlaybackHUDMetrics.resolveResolutionChainSummary(
                sourceWidth: 1920,
                sourceHeight: 1080,
                isInterpolationEnabled: true,
                backendLabel: "ANE神经·LowLatency 960×540+2×",
                qualityPipelineLabel: "关闭"
            ),
            "原片 1920×1080 → 降采 960×540(ANE) → ANE 2×超分 1920×1080"
        )
        XCTAssertEqual(
            PlaybackHUDMetrics.resolveResolutionChainSummary(
                sourceWidth: 3840,
                sourceHeight: 1632,
                isInterpolationEnabled: false,
                backendLabel: "FFmpeg硬解直通",
                qualityPipelineLabel: "关闭"
            ),
            "原片 3840×1632 → 原画直通"
        )
    }

    func testPictureInPicturePolicyAndPreferenceDefaults() {
        XCTAssertTrue(
            PictureInPicturePolicy.canAutoStartFromInline(
                autoPreferenceEnabled: true,
                hasActiveMedia: true,
                isPaused: false
            )
        )
        XCTAssertFalse(
            PictureInPicturePolicy.canAutoStartFromInline(
                autoPreferenceEnabled: false,
                hasActiveMedia: true,
                isPaused: false
            )
        )
        XCTAssertFalse(
            PictureInPicturePolicy.canAutoStartFromInline(
                autoPreferenceEnabled: true,
                hasActiveMedia: true,
                isPaused: true
            )
        )
        XCTAssertTrue(PictureInPicturePolicy.shouldPauseWhenPiPDismissed(isAppActive: false))
        XCTAssertFalse(PictureInPicturePolicy.shouldPauseWhenPiPDismissed(isAppActive: true))

        let vodRange = PictureInPicturePolicy.playbackTimeRange(durationSeconds: 1800)
        XCTAssertEqual(vodRange.duration.seconds, 1800, accuracy: 0.01)
        let liveRange = PictureInPicturePolicy.playbackTimeRange(durationSeconds: 0)
        XCTAssertEqual(liveRange.duration, .positiveInfinity)
    }
}
