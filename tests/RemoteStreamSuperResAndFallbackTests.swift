import XCTest
@testable import GlassMPV

final class RemoteStreamSuperResAndFallbackTests: XCTestCase {
    func testLookaheadFallbackRemoteSpatial2xAndMKVSkipGuards() {
        // 1. Seek/Stall 后 lookahead 连续未命中须允许回退 queryTime（不再永久锁死）
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldFallbackFromLookaheadToCurrentTime(
                presentedCount: 0,
                lookaheadHits: 0,
                didLogFirstFrameAfterReset: true,
                consecutiveLookaheadMissTicks: 0
            )
        )
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldFallbackFromLookaheadToCurrentTime(
                presentedCount: 11819,
                lookaheadHits: 211,
                didLogFirstFrameAfterReset: false,
                consecutiveLookaheadMissTicks: 1
            ),
            "Seek 重置后首帧未吐出前，即使已有历史送显计数也应允许回退 queryTime"
        )
        XCTAssertFalse(
            RemoteOpticalFlowBudgetPlanner.shouldFallbackFromLookaheadToCurrentTime(
                presentedCount: 500,
                lookaheadHits: 120,
                didLogFirstFrameAfterReset: true,
                consecutiveLookaheadMissTicks: 3
            )
        )
        XCTAssertTrue(
            RemoteOpticalFlowBudgetPlanner.shouldFallbackFromLookaheadToCurrentTime(
                presentedCount: 500,
                lookaheadHits: 120,
                didLogFirstFrameAfterReset: true,
                consecutiveLookaheadMissTicks: 8
            ),
            "连续 8 tick 未命中 lookahead 时必须触发当前帧回退恢复"
        )

        // 2. 云端流 spatial2x 仅在 2× 且非 4K 条件下前置入列，多相档位与 4K 必须拒绝
        let plan1440Spatial = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 1440,
            sourceHeight: 810,
            targetFPS: .x2,
            maxInterpolatedFrames: 1,
            requestedSpatial2x: true
        )
        XCTAssertEqual(plan1440Spatial.first?.spatial2x, true)
        XCTAssertEqual(plan1440Spatial.first?.width, 1440)
        XCTAssertEqual(plan1440Spatial.first?.height, 810)
        XCTAssertTrue(plan1440Spatial.contains(where: { !$0.spatial2x && $0.width == 1440 && $0.height == 810 }))

        let plan4KSpatial = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 3840,
            sourceHeight: 2160,
            targetFPS: .x2,
            maxInterpolatedFrames: 1,
            requestedSpatial2x: true
        )
        XCTAssertFalse(plan4KSpatial.contains(where: \.spatial2x))

        let plan60Spatial = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 1440,
            sourceHeight: 810,
            targetFPS: .fps60,
            maxInterpolatedFrames: 3,
            requestedSpatial2x: true
        )
        XCTAssertFalse(plan60Spatial.contains(where: \.spatial2x))

        // 3. 非原生封装文件名应跳过原画直链回退探测
        XCTAssertTrue(StreamContainerMagicProbe.shouldSkipOriginalStreamFallback(fileName: "环太平洋.mkv"))
        XCTAssertTrue(StreamContainerMagicProbe.shouldSkipOriginalStreamFallback(fileName: "demo.WEBM "))
        XCTAssertTrue(StreamContainerMagicProbe.shouldSkipOriginalStreamFallback(fileName: "clip.avi"))
        XCTAssertFalse(StreamContainerMagicProbe.shouldSkipOriginalStreamFallback(fileName: "movie.mp4"))
        XCTAssertFalse(StreamContainerMagicProbe.shouldSkipOriginalStreamFallback(fileName: "movie.mov"))
        XCTAssertFalse(StreamContainerMagicProbe.shouldSkipOriginalStreamFallback(fileName: "stream.m3u8"))
    }

    func testPlaybackSpeedDisplayRefreshScalingAndLateGrace() {
        let baseRate = OpticalFlowTargetFPS.x2.effectiveTargetFPS(sourceFPS: 25.0)
        XCTAssertEqual(baseRate, 50.0, accuracy: 0.01)

        // 25fps × 2× @ 1.5x 倍速需 75fps 屏幕输出，必须突破 60Hz 上探至 120Hz ProMotion
        let scaled15x = OpticalFlowResolutionPlanner.effectiveDisplayRefreshTargetFPS(
            baseTargetFPS: baseRate,
            playbackSpeed: 1.5
        )
        XCTAssertEqual(scaled15x, 75.0, accuracy: 0.01)
        let range15x = OpticalFlowResolutionPlanner.recommendedDisplayFrameRateRange(
            targetFPS: scaled15x,
            isInterpolationEnabled: true,
            maxScreenFPS: 120,
            isLowPowerMode: false
        )
        XCTAssertEqual(range15x.maximum, 120)
        XCTAssertEqual(range15x.preferred, 120)

        // PiP 小窗态收束至 ≤60Hz 节能保稳
        let pipRate = OpticalFlowResolutionPlanner.effectiveDisplayRefreshTargetFPS(
            baseTargetFPS: baseRate,
            playbackSpeed: 1.5,
            isPictureInPictureActive: true
        )
        XCTAssertEqual(pipRate, 60.0, accuracy: 0.01)

        // 高倍速媒体时钟宽限期与墙钟帧预算同步缩放
        XCTAssertEqual(
            OpticalFlowResolutionPlanner.speedAdjustedMaxLateGraceSeconds(baseGraceSeconds: 0.120, playbackSpeed: 1.5),
            0.180,
            accuracy: 0.001
        )
        XCTAssertEqual(
            OpticalFlowResolutionPlanner.effectiveWallClockSourceIntervalMs(sourceFPS: 25.0, playbackSpeed: 2.0),
            20.0,
            accuracy: 0.01
        )
    }

    @MainActor
    func testSubtitleEncodingFFmpegASSAndThermalSuperResGuards() throws {
        // 1. UTF-8 含极少量异常字节时保留可读中文，不整轨落入 GB18030 乱码
        var mixedUTF8 = Data("1\n00:00:01,000 --> 00:00:03,000\n没牙仔带小嗝嗝飞越隐秘之境\n".utf8)
        mixedUTF8.append(0xFF)
        mixedUTF8.append(contentsOf: "\n第二行正常字幕\n".utf8)
        let decodedMixed = SubtitleTextEncodingOption.auto.decode(mixedUTF8)
        XCTAssertTrue(decodedMixed.contains("没牙仔带小嗝嗝飞越隐秘之境"))
        XCTAssertTrue(decodedMixed.contains("第二行正常字幕"))

        // 2. BOM-less UTF-16LE 中文字幕自动识别
        let rawUTF16 = "00:00:01,000 --> 00:00:03,000\n驯龙高手三\n"
        if let utf16Data = rawUTF16.data(using: .utf16LittleEndian) {
            XCTAssertTrue(SubtitleTextEncodingOption.auto.decode(utf16Data).contains("驯龙高手三"))
        }

        // 3. FFmpeg ASS 标准 Dialogue (9 逗号) 与 ReadOrder (8 逗号) 精确切分，保留台词内逗号
        let stdASS = "Dialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,{\\pos(960,980)}没牙仔, 起飞！\\N准备降落"
        XCTAssertEqual(SubtitleParser.extractFFmpegASSDialogueText(stdASS), "没牙仔, 起飞！\n准备降落")
        let readOrderASS = "12,0,Default,,0,0,0,Effect,你好，世界"
        XCTAssertEqual(SubtitleParser.extractFFmpegASSDialogueText(readOrderASS), "你好，世界")
        XCTAssertEqual(SubtitleParser.extractFFmpegASSDialogueText("12,0,Default,,0,0,0,,你好，世界"), "你好，世界")

        // 4. 2.35:1 超宽屏 4K ANE 降采 (1920×816) 不得误触原画模式自动 MetalFX；720p 仍可触发
        XCTAssertFalse(
            MetalVideoEnhancer.shouldAutoMetalFXUpscaleOpticalFlow(
                preset: .off,
                allowPassthrough: true,
                isDownsampledOpticalFlow: true,
                thermalState: .nominal,
                outputFPS: 48.0,
                inputWidth: 1920,
                inputHeight: 816
            )
        )
        XCTAssertTrue(
            MetalVideoEnhancer.shouldAutoMetalFXUpscaleOpticalFlow(
                preset: .off,
                allowPassthrough: true,
                isDownsampledOpticalFlow: true,
                thermalState: .nominal,
                outputFPS: 48.0,
                inputWidth: 1280,
                inputHeight: 720
            )
        )

        // 5. 无温控降档 + 视口精确像素封顶 + MetalFX 后级免冗余采样参数裁剪
        let seriousBudget = VideoEnhancementPlanner.effectiveUpscaleBudget(outputFPS: 48.0, thermalState: .serious)
        XCTAssertTrue(seriousBudget.allowSpatialUpscale)
        XCTAssertEqual(seriousBudget.maxLongSide, 3840)
        XCTAssertEqual(seriousBudget.maxShortSide, 2160)
        let criticalBudget = VideoEnhancementPlanner.effectiveUpscaleBudget(outputFPS: 48.0, thermalState: .critical)
        XCTAssertTrue(criticalBudget.allowSpatialUpscale)
        XCTAssertEqual(criticalBudget.maxLongSide, 3840)
        XCTAssertEqual(criticalBudget.maxShortSide, 2160)

        let oledViewport = VideoEnhancementPlanner.viewportMatchedUpscaleBudget(
            upscaleBudget: seriousBudget,
            drawableWidth: 2796,
            drawableHeight: 1290
        )
        XCTAssertEqual(oledViewport.maxLongSide, 2796)
        XCTAssertEqual(oledViewport.maxShortSide, 1290)
        let up1080OLED = try XCTUnwrap(
            VideoEnhancementPlanner.recommendedUpscaleDimensions(
                inputWidth: 1920,
                inputHeight: 1080,
                maxLongSide: oledViewport.maxLongSide,
                maxShortSide: oledViewport.maxShortSide
            )
        )
        XCTAssertEqual(up1080OLED.width, 2292)
        XCTAssertEqual(up1080OLED.height, 1290)

        let display4KViewport = VideoEnhancementPlanner.viewportMatchedUpscaleBudget(
            upscaleBudget: seriousBudget,
            drawableWidth: 3840,
            drawableHeight: 2160
        )
        XCTAssertEqual(display4KViewport.maxLongSide, 3840)
        XCTAssertEqual(display4KViewport.maxShortSide, 2160)

        XCTAssertTrue(
            VideoEnhancementPlanner.shouldSkipRedundantMetalFXPass(
                preset: .lowResSuperRes,
                inputWidth: 1920,
                inputHeight: 1080,
                outputWidth: 2560,
                outputHeight: 1440,
                drawableWidth: 1920,
                drawableHeight: 1080,
                outputFPS: 48.0
            )
        )
        XCTAssertFalse(
            VideoEnhancementPlanner.shouldSkipRedundantMetalFXPass(
                preset: .lowResSuperRes,
                inputWidth: 1920,
                inputHeight: 1080,
                outputWidth: 2292,
                outputHeight: 1290,
                drawableWidth: 2796,
                drawableHeight: 1290,
                outputFPS: 48.0
            )
        )

        let baseLowRes = VideoEnhancementPlanner.parameters(for: .lowResSuperRes, strength: .standard)
        let balancedLowRes = VideoEnhancementPlanner.postMetalFXBalancedParameters(
            base: baseLowRes,
            preset: .lowResSuperRes,
            outputFPS: 48.0,
            scaleRatio: 1.79
        )
        XCTAssertEqual(balancedLowRes.deblurStrength, 0, accuracy: 0.0001)
        XCTAssertEqual(balancedLowRes.lineDarken, 0, accuracy: 0.0001)
        XCTAssertGreaterThan(balancedLowRes.casStrength, 0)
        XCTAssertLessThanOrEqual(balancedLowRes.casStrength, 0.45)

        let balancedMild1080 = VideoEnhancementPlanner.postMetalFXBalancedParameters(
            base: baseLowRes,
            preset: .lowResSuperRes,
            outputFPS: 48.0,
            scaleRatio: 1.19
        )
        XCTAssertEqual(balancedMild1080.deblurStrength, 0, accuracy: 0.0001)
        XCTAssertEqual(balancedMild1080.casStrength, 0, accuracy: 0.0001)
        XCTAssertLessThan(balancedMild1080.clarityStrength, baseLowRes.clarityStrength)
    }

    @MainActor
    func testPiPReturnPolicyBig5AutoDecodeAndPiPSubtitleCompositor() throws {
        // 1. 画中画返回 App（无论点击还原或从后台切回前台）不得在 inactive 过渡瞬间误暂停
        XCTAssertFalse(
            PictureInPicturePolicy.shouldPauseWhenPiPDismissed(
                isAppActive: false,
                isRestoringUserInterface: true
            )
        )
        XCTAssertTrue(
            PictureInPicturePolicy.shouldPauseWhenPiPDismissed(
                isAppActive: false,
                isRestoringUserInterface: false
            )
        )
        XCTAssertTrue(
            PictureInPicturePolicy.shouldAutoStopPiPOnForegroundReturn(
                wasAppInBackground: true,
                isPictureInPictureActive: true
            )
        )
        XCTAssertFalse(
            PictureInPicturePolicy.shouldAutoStopPiPOnForegroundReturn(
                wasAppInBackground: false,
                isPictureInPictureActive: true
            )
        )

        // 2. 繁體 Big5 字幕自动识别不得被 GB18030 加分抢占成汉字乱码；切新片重置手动编码锁
        let big5Sample = "1\n00:00:01,000 --> 00:00:04,000\n沒牙仔與小嗝嗝飛越隱秘之境，這是繁體中文字幕測試！\n"
        if let big5Enc = SubtitleTextEncodingOption.big5.stringEncoding,
           let big5Data = big5Sample.data(using: big5Enc) {
            let decoded = SubtitleTextEncodingOption.auto.decode(big5Data)
            XCTAssertTrue(decoded.contains("繁體中文字幕測試"), "Big5 被误判为其它编码: \(decoded)")
        }

        let suiteName = "glassmpv.test.sub.reset.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let mgr = SubtitleManager(defaults: defaults)
        mgr.style.preferredEncoding = .gb18030
        mgr.resetForNewMedia()
        XCTAssertEqual(mgr.style.preferredEncoding, .auto)

        // 3. 画中画纯 CPU 字幕合成器应能安全写入 NV12 像素缓冲区底部的字幕区域且不改变尺寸
        var pbOpt: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        CVPixelBufferCreate(
            kCFAllocatorDefault,
            640,
            360,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            attrs as CFDictionary,
            &pbOpt
        )
        let srcPB = try XCTUnwrap(pbOpt)
        CVPixelBufferLockBaseAddress(srcPB, [])
        if let yPtr = CVPixelBufferGetBaseAddressOfPlane(srcPB, 0)?.assumingMemoryBound(to: UInt8.self) {
            memset(yPtr, 20, CVPixelBufferGetBytesPerRowOfPlane(srcPB, 0) * 360)
        }
        CVPixelBufferUnlockBaseAddress(srcPB, [])

        let compositor = PiPSubtitleCompositor()
        let snapshot = PiPSubtitleSnapshot(
            lines: ["没牙仔起飞吧！"],
            bitmap: nil,
            style: .default
        )
        let composited = compositor.compositeIfNeeded(sourceBuffer: srcPB, snapshot: snapshot)
        XCTAssertEqual(CVPixelBufferGetWidth(composited), 640)
        XCTAssertEqual(CVPixelBufferGetHeight(composited), 360)

        CVPixelBufferLockBaseAddress(composited, .readOnly)
        var maxBottomLuma: UInt8 = 0
        if let yPtr = CVPixelBufferGetBaseAddressOfPlane(composited, 0)?.assumingMemoryBound(to: UInt8.self) {
            let stride = CVPixelBufferGetBytesPerRowOfPlane(composited, 0)
            for row in 220..<355 {
                let rowOff = row * stride
                for col in 160..<480 {
                    let v = yPtr[rowOff + col]
                    if v > maxBottomLuma { maxBottomLuma = v }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(composited, .readOnly)
        XCTAssertGreaterThan(maxBottomLuma, 100)
    }

    @MainActor
    func testSubtitlePGSSlidingQueueManualTrackGuardAndSeekWorkerReset() throws {
        // 1. PGS 图形字幕队列不应因超前解封装的清屏包或下句提前抹零
        let suiteName = "glassmpv.test.pgs.queue.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let mgr = SubtitleManager(defaults: defaults)

        var receivedEncodings: [SubtitleTextEncodingOption] = []
        mgr.ffmpegSubtitleEncodingHandler = { receivedEncodings.append($0) }

        let sub4 = SubtitleTrackOption(
            id: "ffmpeg-sub:4",
            displayName: "简体 PGS",
            detail: "FFmpeg 内封图形(PGS/VobSub) · chs",
            source: .embedded(optionIndex: 4, languageCode: "chs", displayName: "简体 PGS")
        )
        mgr.attachFFmpegEmbeddedTracks([sub4])

        let rgba = Data(repeating: 255, count: 16 * 8 * 4)
        let bmp1 = FFmpegSubtitleBitmapFrame(
            rgbaData: rgba, width: 16, height: 8, x: 100, y: 800,
            canvasWidth: 1920, canvasHeight: 1080, startTime: 10.0, expiresAt: 14.5
        )
        let clear1 = FFmpegSubtitleBitmapFrame.clearMarker(atPTS: 12.2)
        let bmp2 = FFmpegSubtitleBitmapFrame(
            rgbaData: rgba, width: 16, height: 8, x: 120, y: 820,
            canvasWidth: 1920, canvasHeight: 1080, startTime: 15.0, expiresAt: 19.0
        )
        mgr.updateFFmpegSubtitleBitmap(bmp1)
        mgr.updateFFmpegSubtitleBitmap(clear1)
        mgr.updateFFmpegSubtitleBitmap(bmp2)

        mgr.updateFFmpegEmbeddedLines(["第一句内封字幕"], startTime: 10.0, expiresAt: 14.0)
        mgr.updateFFmpegEmbeddedLines(["第二句提前解封装"], startTime: 25.0, expiresAt: 29.0)
        XCTAssertEqual(mgr.displayLines(at: 11.5), ["第一句内封字幕"])
        XCTAssertEqual(mgr.displayLines(at: 26.5), ["第二句提前解封装"])

        XCTAssertEqual(mgr.displayBitmap(at: 11.0)?.startTime, 10.0)
        XCTAssertNil(mgr.displayBitmap(at: 13.0))
        XCTAssertEqual(mgr.displayBitmap(at: 16.5)?.startTime, 15.0)

        // 2. 用户手动切换字幕后，异步云盘目录扫完携带的旧 preferredTrackID 不得覆盖手动选择
        mgr.selectTrack(sub4, isAutoSelection: false)
        XCTAssertEqual(receivedEncodings.last, .auto)
        let cloudOld = CloudSubtitleCandidate(
            id: "old-cloud-id",
            name: "old.srt",
            fileExtension: "srt",
            sourceKind: .quark,
            directURL: URL(string: "https://example.com/old.srt")
        )
        mgr.attachCloudCandidates([cloudOld], preferredTitle: "驯龙高手", preferredTrackID: "cloud:old-cloud-id")
        XCTAssertEqual(mgr.selectedTrackID, "ffmpeg-sub:4")

        // 3. RemoteStreamOpticalFlowWorker Seek 轻量 reset 不应中断或触发异常状态 + 4K超分协同选档
        let rawCaps4K = RemoteOpticalFlowBudgetPlanner.resolutionCaps(forTargetFPS: .x2, maxInterpolatedFrames: 1, preferQualityEnhancementCoop: false)
        XCTAssertEqual(rawCaps4K.first?.0, 1920)
        let coopCaps4K = RemoteOpticalFlowBudgetPlanner.resolutionCaps(forTargetFPS: .x2, maxInterpolatedFrames: 1, preferQualityEnhancementCoop: true)
        XCTAssertEqual(coopCaps4K.first?.0, 1440)
        XCTAssertEqual(coopCaps4K.first?.1, 810)
        let coopPlan4K = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 3840, sourceHeight: 2160, targetFPS: .x2, maxInterpolatedFrames: 1, preferQualityEnhancementCoop: true
        )
        XCTAssertEqual(coopPlan4K.first?.width, 1440)
        XCTAssertEqual(coopPlan4K.first?.height, 810)

        let worker = RemoteStreamOpticalFlowWorker(
            targetFPS: .fps60,
            sourceFPS: 25.0,
            playbackSpeed: 1.5,
            preferQualityEnhancementCoop: true,
            onBatch: { _, _, _, _ in }
        )
        worker.notifyRenderBusyDrop()
        worker.updateQualityEnhancementCooperation(false)
        worker.reset()
        XCTAssertEqual(worker.pendingInputCountSnapshot(), 0)
        worker.shutdown()
    }
}
