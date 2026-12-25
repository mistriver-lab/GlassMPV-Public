import Foundation
import os
import SwiftUI
import UIKit
import XCTest
@testable import GlassMPV

final class RegressionGuardrailTests: XCTestCase {
    @MainActor
    private func withHostedView<V: View>(
        _ view: V,
        size: CGSize,
        body: (UIHostingController<V>) -> Void
    ) {
        let host = UIHostingController(rootView: view)
        host.safeAreaRegions = []
        host.view.frame = CGRect(origin: .zero, size: size)
        host.view.backgroundColor = .black

        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first
        if let keyWindow = scene?.windows.first(where: \.isKeyWindow) ?? scene?.windows.first {
            keyWindow.addSubview(host.view)
            defer { host.view.removeFromSuperview() }
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.20))
            body(host)
        } else if let scene {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(origin: .zero, size: size)
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.20))
            body(host)
        } else {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.20))
            body(host)
        }
    }

    @MainActor
    func testTopBarLongTitleDoesNotWrapSystemStatusPill() {
        let pillHost = UIHostingController(rootView: PlayerSystemStatusPill())
        pillHost.safeAreaRegions = []
        let naturalSize = pillHost.sizeThatFits(in: CGSize(width: 240, height: 120))
        XCTAssertGreaterThanOrEqual(naturalSize.width, 30.0)
        XCTAssertLessThanOrEqual(naturalSize.height, 36.0, "时间/电量胶囊高度必须保持单行")

        var pillSize: CGSize = .zero
        let row = HStack(spacing: 10) {
            Text("How.to.Train.Your.Dragon.2010.BluRay.2160p.x265.10bit.HDR.4Audios.DTS-HD.MA.7.1.TrueHD.Atmos.mUHD-FRDS.mkv")
                .font(.subheadline.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 8)
            PlayerSystemStatusPill()
                .fixedSize(horizontal: true, vertical: true)
                .layoutPriority(2)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { pillSize = $0 }
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { _ in
                    Circle().frame(width: 34, height: 34)
                }
            }
            .fixedSize(horizontal: true, vertical: true)
            .layoutPriority(2)
        }
        .frame(width: 460)

        withHostedView(row, size: CGSize(width: 460, height: 60)) { _ in
            XCTAssertGreaterThanOrEqual(pillSize.width, 30.0, "时间/电量胶囊宽度应完整保留")
            XCTAssertGreaterThan(pillSize.height, 0)
            XCTAssertLessThanOrEqual(pillSize.height, 36.0, "长片名不允许将时间胶囊挤压成多行竖排")
        }
    }

    @MainActor
    func testCachedBitmapSubtitleImageViewRendersFirstFramePixels() {
        let w = 120
        let h = 60
        let rgba = Data(repeating: 255, count: w * h * 4)
        let frame = FFmpegSubtitleBitmapFrame(
            rgbaData: rgba,
            width: w,
            height: h,
            x: 100,
            y: 60,
            canvasWidth: 320,
            canvasHeight: 180,
            startTime: 1.0,
            expiresAt: 10.0
        )
        XCTAssertNotNil(frame.makeUIImage())

        let canvasSize = CGSize(width: 320, height: 180)
        let subView = ZStack {
            Color.black
            CachedBitmapSubtitleImageView(bitmap: frame, canvasSize: canvasSize)
        }
        .frame(width: canvasSize.width, height: canvasSize.height)

        let renderer = ImageRenderer(content: subView)
        renderer.scale = 1.0
        guard let cg = renderer.cgImage else {
            XCTFail("ImageRenderer 未生成图形字幕 CGImage")
            return
        }
        let width = Int(canvasSize.width)
        let height = Int(canvasSize.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            XCTFail("无法创建像素检验上下文")
            return
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        var brightPixels = 0
        for idx in stride(from: 0, to: pixels.count - 3, by: 4) {
            if pixels[idx] > 200 && pixels[idx + 1] > 200 && pixels[idx + 2] > 200 {
                brightPixels += 1
            }
        }
        XCTAssertGreaterThan(brightPixels, 5000, "ZStack 与初始化预载必须保证首帧 PGS 图形字幕完整绘出")
    }

    func testDiagnosticTimelineCompactsConsecutivePausedRowsOnly() {
        var lines = [
            "[20:47:54.000] [ANE] 播放中 t=1501.0s 3840x1632 fps=24.0->48.0 mem=640.0MB",
            "[20:47:56.000] [ANE] 播放中 t=1503.0s 3840x1632 fps=24.0->47.9 mem=641.2MB"
        ]
        for idx in 0..<12 {
            let mem = String(format: "%.1f", 642.0 + Double(idx) * 0.2)
            lines.append("[20:47:\(String(format: "%02d", 10 + idx)).000] [ANE] 已暂停 t=1503.4s 3840x1632 fps=24.0->39.8 q=13 mem=\(mem)MB")
        }
        lines.append("[20:48:30.000] [ANE] 播放中 t=1505.0s 3840x1632 fps=24.0->48.1 mem=645.0MB")

        let compacted = DiagnosticLogExporter.compactTimelineLines(lines)
        XCTAssertEqual(compacted.count, 6)
        XCTAssertTrue(compacted[3].contains("已暂停状态折叠 10 条重复采样"))

        let report = DiagnosticLogExporter.buildReport(
            version: "v0.1.0-beta.63",
            engineName: "ANE 光流核",
            playbackState: "已暂停",
            resolution: "3840×1632",
            fpsSummary: "24.0 → 48.0 fps",
            decoderSummary: "HEVC",
            is4KGated: true,
            runtimeTimeline: lines,
            selfCheck: "PASS",
            opticalLogs: ["[ane] ok"]
        )
        XCTAssertTrue(report.contains("--- Runtime Telemetry Timeline (15, 折叠后 6) ---"))
        XCTAssertTrue(report.contains("已暂停状态折叠 10 条重复采样"))
    }

    func testTemporarySpeedBoostContractPreventsBudgetDowngradeOnHold2x() {
        var guardState = OpticalFlowBudgetGuard(
            windowSize: 10,
            overloadRatioThreshold: 0.86,
            consecutiveOverloadWindowsRequired: 2,
            maxConsecutiveCatchUpSkips: 5,
            cooldownPairs: 24
        )
        var action: OpticalFlowBudgetGuard.Action = .keep
        for _ in 0..<20 {
            action = guardState.recordPair(
                processMs: 26.5,
                sourceIntervalMs: 20.9,
                skippedForCatchUp: false,
                canDowngradeResolution: true,
                canDowngradeTargetFPS: false
            )
            if action == .downgradeResolution { break }
        }
        XCTAssertEqual(action, .downgradeResolution, "无保护时 2x 倍速预算减半必定触发降分辨率")

        let worker = RemoteStreamOpticalFlowWorker(targetFPS: .x2, sourceFPS: 24.0) { _, _, _, _ in }
        worker.setTemporarySpeedBoost(true)
        XCTAssertTrue(worker.readIsTemporarySpeedBoost())
        worker.setTemporarySpeedBoost(false)
        XCTAssertFalse(worker.readIsTemporarySpeedBoost())
        XCTAssertGreaterThanOrEqual(worker.warmupPairsRemaining, 6)
    }

    func testFFmpegStateTransitionsPauseStarvationAndBackgroundSuspend() {
        let session = FFmpegDemuxDecodeSession(url: URL(fileURLWithPath: "/tmp/nonexistent.mkv"), autoPlay: false)
        session.anchorClockIfNeeded(at: 88.0)
        session.controlLock.withLock { $0.isRebuffering = true }
        session.clockState.setAudioStarved(true, atPTS: 88.0)
        session.setPaused(true)
        session.setPaused(false)
        Thread.sleep(forTimeInterval: 0.03)
        XCTAssertGreaterThan(session.clockState.currentClockSeconds(), 88.015)

        XCTAssertFalse(session.setVideoDecodingSuspended(true))
        XCTAssertTrue(session.controlLock.withLock { $0.videoDecodingSuspended })
        XCTAssertTrue(session.setVideoDecodingSuspended(false))
        XCTAssertTrue(session.controlLock.withLock { !$0.videoDecodingSuspended && $0.needsVideoCodecReopen })

        let timing = FFmpegSubtitleTimingPolicy.resolveTiming(
            subPTS: 0,
            pktPTS: 120_500,
            pktDTS: 120_500,
            noPTSValue: Int64.min,
            timeBase: 0.001,
            fallbackClockSeconds: 5.0,
            startDisplayTimeMs: 0,
            endDisplayTimeMs: UInt32.max,
            pktDuration: 0,
            isBitmapCodec: true
        )
        XCTAssertEqual(timing.basePTS, 120.5, accuracy: 0.001)
        XCTAssertEqual(timing.startTime, 120.5, accuracy: 0.001)
        XCTAssertEqual(timing.expiresAt, 135.5, accuracy: 0.001)
    }

    func testPlaybackLifecycleStateMachineAllCriticalTransitions() {
        var sm = FFmpegPlaybackStateMachine()
        XCTAssertEqual(sm.phase, .idle)

        _ = sm.reduce(.seekStarted(hasActiveAudio: true))
        XCTAssertTrue(sm.awaitingInitialAudioPrebuffer)
        let anchorFx = sm.reduce(.anchorClock(pts: 10.0))
        XCTAssertEqual(anchorFx.shouldSetAudioStarvedAtPTS, nil)
        let resumePrebufFx = sm.reduce(.userResume)
        XCTAssertEqual(sm.phase, .prebuffering)
        XCTAssertTrue(resumePrebufFx.shouldResumeAudioOutput)
        let prebufDone = sm.reduce(.prebufferReady)
        XCTAssertEqual(sm.phase, .playing)
        XCTAssertTrue(prebufDone.shouldClearAudioStarved)

        let underrun = sm.reduce(.audioUnderrun(atPTS: 12.5))
        XCTAssertEqual(sm.phase, .rebuffering)
        XCTAssertEqual(underrun.shouldSetAudioStarvedAtPTS, 12.5)
        let pauseFx = sm.reduce(.userPause)
        XCTAssertEqual(sm.phase, .paused)
        XCTAssertTrue(pauseFx.shouldClearAudioStarved)
        XCTAssertEqual(pauseFx.shouldNotifyBuffering, false)
        let pausedCfgFx = sm.reduce(.audioEngineConfigurationChanged)
        XCTAssertTrue(pausedCfgFx.shouldRebuildAudioEngine)
        XCTAssertFalse(pausedCfgFx.shouldResumeAudioOutput)

        _ = sm.reduce(.userResume)
        XCTAssertEqual(sm.phase, .playing)
        let bgFx = sm.reduce(.enterBackgroundWithoutPiP)
        XCTAssertEqual(sm.phase, .backgroundAudioOnly)
        XCTAssertTrue(bgFx.shouldFlushVideoPacketQueue)
        let fgFx = sm.reduce(.returnToForeground)
        XCTAssertEqual(sm.phase, .recovering)
        XCTAssertTrue(fgFx.shouldResyncVideoDecoder)

        let resetFx = sm.reduce(.mediaServicesReset)
        XCTAssertTrue(resetFx.shouldRebuildAudioEngine)
        XCTAssertTrue(resetFx.shouldResyncVideoDecoder)

        _ = sm.reduce(.stop)
        XCTAssertEqual(sm.phase, .stopped)
        XCTAssertEqual(sm.reduce(.userResume), FFmpegLifecycleEffects())
    }

    func testFFmpegSessionHandlesConfigChangeAndMediaServicesReset() {
        let session = FFmpegDemuxDecodeSession(url: URL(fileURLWithPath: "/tmp/nonexistent.mkv"), autoPlay: true)
        let resyncPTSLock = OSAllocatedUnfairLock<[Double]>(initialState: [])
        session.onVideoDecoderNeedsResync = { pts in
            resyncPTSLock.withLock { $0.append(pts) }
        }
        session.anchorClockIfNeeded(at: 64.0)
        XCTAssertEqual(session.currentLifecyclePhase(), .playing)

        session.handleAudioEngineConfigurationChange()
        session.handleMediaServicesReset()
        XCTAssertTrue(session.controlLock.withLock { $0.needsVideoCodecReopen })
        XCTAssertEqual(session.currentLifecyclePhase(), .recovering)
        let captured = resyncPTSLock.withLock { $0 }
        XCTAssertFalse(captured.isEmpty)
        XCTAssertGreaterThanOrEqual(captured.last ?? 0, 64.0)
    }

    func testStage3PlayerInteractionStateMachineTransitions() {
        var sm = PlayerInteractionStateMachine()
        XCTAssertEqual(sm.effectiveSpeed, 1.0)

        // 1. 长按 2x 开启与结束恢复原倍速
        let holdStart = sm.reduce(.beginHoldFastForward(hasActiveMedia: true))
        XCTAssertEqual(holdStart.setTemporarySpeedBoost, true)
        XCTAssertEqual(holdStart.applySpeed, 2.0)
        XCTAssertTrue(sm.isHoldFastForwarding)
        XCTAssertEqual(sm.effectiveSpeed, 2.0)

        let holdEnd = sm.reduce(.endHoldFastForward)
        XCTAssertEqual(holdEnd.setTemporarySpeedBoost, false)
        XCTAssertEqual(holdEnd.applySpeed, 1.0)
        XCTAssertFalse(sm.isHoldFastForwarding)

        // 2. 2.0x 下长按升至 2.5x，2.75x 下长按封顶 3.0x
        _ = sm.reduce(.setBaseSpeed(2.0))
        let hold25 = sm.reduce(.beginHoldFastForward(hasActiveMedia: true))
        XCTAssertEqual(hold25.applySpeed, 2.5)
        _ = sm.reduce(.endHoldFastForward)

        _ = sm.reduce(.setBaseSpeed(2.75))
        let hold30 = sm.reduce(.beginHoldFastForward(hasActiveMedia: true))
        XCTAssertEqual(hold30.applySpeed, 3.0)

        // 3. 长按期间触发 enterBackground / userPaused / setBaseSpeed / routeDisconnected / closeToHome 均应自动取消 boost 并恢复 baseSpeed
        let bgDuringHold = sm.reduce(.enterBackground(hasActiveMedia: true, isPaused: false))
        XCTAssertEqual(bgDuringHold.setTemporarySpeedBoost, false)
        XCTAssertEqual(bgDuringHold.applySpeed, 2.75)
        XCTAssertFalse(sm.isHoldFastForwarding)
        XCTAssertTrue(sm.isAppInBackground)
        XCTAssertTrue(sm.wasPlayingBeforeBackgroundOrPiP)

        // 后台进 PiP 再返回前台应自动退出 PiP 且保持播放
        _ = sm.reduce(.pipActiveChanged(true))
        let fgWithPiP = sm.reduce(.returnToForeground(hasActiveMedia: true, isPaused: false))
        XCTAssertTrue(fgWithPiP.shouldAutoStopPiP)
        XCTAssertEqual(fgWithPiP.shouldResumeFromPiPReturn, true)
        XCTAssertFalse(sm.isAppInBackground)

        // 后台关闭 PiP 后返回前台不误播
        _ = sm.reduce(.enterBackground(hasActiveMedia: true, isPaused: false))
        _ = sm.reduce(.pipActiveChanged(true))
        _ = sm.reduce(.pipDismissedInBackground)
        _ = sm.reduce(.pipActiveChanged(false))
        let fgAfterDismiss = sm.reduce(.returnToForeground(hasActiveMedia: true, isPaused: true))
        XCTAssertFalse(fgAfterDismiss.shouldAutoStopPiP)
        XCTAssertNil(fgAfterDismiss.shouldResumeFromPiPReturn)

        // userPaused / setBaseSpeed / routeDisconnected / closeToHome 取消长按
        _ = sm.reduce(.setBaseSpeed(1.25))
        _ = sm.reduce(.beginHoldFastForward(hasActiveMedia: true))
        let pauseCancel = sm.reduce(.userPaused)
        XCTAssertEqual(pauseCancel.setTemporarySpeedBoost, false)
        XCTAssertEqual(pauseCancel.applySpeed, 1.25)

        _ = sm.reduce(.beginHoldFastForward(hasActiveMedia: true))
        let speedCancel = sm.reduce(.setBaseSpeed(1.5))
        XCTAssertEqual(speedCancel.setTemporarySpeedBoost, false)
        XCTAssertEqual(speedCancel.applySpeed, 1.5)

        _ = sm.reduce(.beginHoldFastForward(hasActiveMedia: true))
        let routeCancel = sm.reduce(.routeDisconnected)
        XCTAssertEqual(routeCancel.setTemporarySpeedBoost, false)
        XCTAssertEqual(routeCancel.applySpeed, 1.5)

        _ = sm.reduce(.beginHoldFastForward(hasActiveMedia: true))
        let closeCancel = sm.reduce(.closeToHome)
        XCTAssertEqual(closeCancel.setTemporarySpeedBoost, false)
        XCTAssertEqual(closeCancel.applySpeed, 1.5)
        XCTAssertFalse(sm.isPictureInPictureActive)
    }

    @MainActor
    func testSubtitleManagerPreservesLiveBitmapsUnder75sDemuxLead() {
        let manager = SubtitleManager()
        let track = SubtitleTrackOption(
            id: "ffmpeg-sub:5",
            displayName: "简体中文 (PGS)",
            detail: "图形字幕",
            source: .embedded(optionIndex: 5, languageCode: "chi", displayName: "简体中文 (PGS)")
        )
        manager.attachFFmpegEmbeddedTracks([track])

        // 模拟当前播放进度在 t = 100.0s
        XCTAssertNil(manager.displayBitmap(at: 100.0))

        let makeFrame: (Double, Double) -> FFmpegSubtitleBitmapFrame = { start, expires in
            FFmpegSubtitleBitmapFrame(
                rgbaData: Data(repeating: 255, count: 16),
                width: 2,
                height: 2,
                x: 10,
                y: 10,
                canvasWidth: 1920,
                canvasHeight: 1080,
                startTime: start,
                expiresAt: expires
            )
        }

        // 当前与近期未来字幕（t=102s, 110s）
        manager.updateFFmpegSubtitleBitmap(makeFrame(102.0, 106.0))
        manager.updateFFmpegSubtitleBitmap(makeFrame(110.0, 114.0))

        // 模拟 demux 队列领先 75 秒预解码到 t = 177s 的字幕
        manager.updateFFmpegSubtitleBitmap(makeFrame(177.0, 181.0))

        // 播放到 103.5s 与 111.5s 时，绝不能被 75 秒超前的解码包误删
        let at103 = manager.displayBitmap(at: 103.5)
        XCTAssertNotNil(at103, "75s 超前 demux 不应淘汰当前正在播放的 PGS 字幕")
        XCTAssertEqual(at103?.startTime, 102.0)

        let at111 = manager.displayBitmap(at: 111.5)
        XCTAssertNotNil(at111, "75s 超前 demux 不应淘汰近期即将播放的 PGS 字幕")
        XCTAssertEqual(at111?.startTime, 110.0)
    }

    func testStage4IPadLargeScreen2KPlanAndAbundantUpgrade() {
        // 11 寸 iPad Pro (2388x1668 / 2420x1668)：剔除必报 -19730 的 2304/1536 假档，全档解锁标准 16:9 [LB1080]/[LB720] 与 VTSR 2.0x 2K 输出
        let ipadPlan2x = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 3840,
            sourceHeight: 1632,
            targetFPS: .x2,
            maxInterpolatedFrames: 1,
            screenMaxLongSide: 2388,
            screenMaxShortSide: 1668
        )
        XCTAssertEqual(ipadPlan2x.map(\.width), [1920, 1280, 960])
        XCTAssertEqual(ipadPlan2x.map(\.height), [1080, 720, 408])
        XCTAssertTrue(ipadPlan2x[0].isLetterboxPadded)
        XCTAssertEqual(ipadPlan2x[0].letterboxActiveHeight, 816)
        XCTAssertTrue(ipadPlan2x[1].isLetterboxPadded)
        XCTAssertEqual(ipadPlan2x[1].letterboxActiveHeight, 544)

        // iPad 60fps 与 120fps 不再复用 iPhone 720p/480p 低清表，解锁 1080p 与 120fps VTSR
        let ipadPlan60 = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 3840,
            sourceHeight: 2160,
            targetFPS: .fps60,
            maxInterpolatedFrames: 3,
            screenMaxLongSide: 2420,
            screenMaxShortSide: 1668
        )
        XCTAssertEqual(ipadPlan60.map(\.height), [1080, 720, 540])

        let ipadPlan120 = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 3840,
            sourceHeight: 2160,
            targetFPS: .fps120,
            maxInterpolatedFrames: 4,
            screenMaxLongSide: 2420,
            screenMaxShortSide: 1668
        )
        XCTAssertEqual(ipadPlan120.map(\.height), [1080, 720, 540])
        XCTAssertTrue(RemoteOpticalFlowBudgetPlanner.shouldEnableANEVTSuperResolution(
            targetFPS: .fps120,
            sourceWidth: 3840,
            sourceHeight: 2160,
            candidateWidth: 1280,
            candidateHeight: 720,
            vtsrDisabledForSession: false,
            isLargeTabletScreen: true
        ))
        let ipadVTSRBounds = RemoteOpticalFlowBudgetPlanner.vtsrTargetOutputBounds(
            isLargeTabletScreen: true,
            capTo1080p: false,
            targetFPS: .x2
        )
        XCTAssertEqual(ipadVTSRBounds.maxWidth, 2560)
        XCTAssertEqual(ipadVTSRBounds.maxHeight, 1440)
        XCTAssertEqual(ipadVTSRBounds.preferredScale, 2.0, accuracy: 0.01)

        // 本地解码与画布上限在 iPad 11 寸同步解锁
        let localIPadPlan120 = OpticalFlowResolutionPlanner.buildCandidatePlan(
            sourceWidth: 3840,
            sourceHeight: 2160,
            requestedSpatial2x: false,
            lowLatencySupported: true,
            frcSupported: false,
            maxInterpolatedFrames: 4,
            screenMaxLongSide: 2388,
            screenMaxShortSide: 1668
        )
        XCTAssertEqual(localIPadPlan120.map(\.height), [1080, 720, 540])
        XCTAssertEqual(
            SampleBufferDisplayContainerView.recommendedMetalMaxLongSide(
                outputFPS: 120.0,
                allowSpatialUpscale: false,
                isLargeTabletScreen: true,
                nativeScreenLongSide: 2420.0
            ),
            2420.0
        )

        // iPad ~10:7 屏 (2388x1668) 播放 16:9 / 宽银幕影片按真实有效视频区封顶，消除黑边区过超分至 2560x1440
        let ipadActiveVP = VideoEnhancementPlanner.activeVideoViewportPixels(
            videoWidth: 1280,
            videoHeight: 692,
            drawableWidth: 2388,
            drawableHeight: 1668
        )
        XCTAssertEqual(ipadActiveVP.width, 2388)
        XCTAssertEqual(ipadActiveVP.height, 1292)

        // iPhone (2556x1179) 保持 1920x1080 上限不变
        let iphonePlan = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 3840,
            sourceHeight: 1632,
            targetFPS: .x2,
            maxInterpolatedFrames: 1,
            screenMaxLongSide: 2556,
            screenMaxShortSide: 1179
        )
        XCTAssertEqual(iphonePlan.map(\.width), [1920, 1536, 1280, 960])

        // 算力长期富余自动回升判定
        XCTAssertFalse(RemoteOpticalFlowBudgetPlanner.shouldAttemptResolutionUpgrade(
            candidateIndex: 0, processMs: 16.0, sourceIntervalMs: 41.7,
            thermalState: .nominal, abundantStreak: 60, upgradesPerformed: 0
        ))
        XCTAssertTrue(RemoteOpticalFlowBudgetPlanner.shouldAttemptResolutionUpgrade(
            candidateIndex: 2, processMs: 16.6, sourceIntervalMs: 41.7,
            thermalState: .nominal, abundantStreak: 60, upgradesPerformed: 0
        ))
        XCTAssertTrue(RemoteOpticalFlowBudgetPlanner.shouldAttemptResolutionUpgrade(
            candidateIndex: 2, processMs: 16.6, sourceIntervalMs: 41.7,
            thermalState: .fair, abundantStreak: 60, upgradesPerformed: 0
        ))
    }

    func testWidescreenLetterbox1080AndPostMetalFXDownsampleSharpen() {
        let widescreenPlan = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 3840,
            sourceHeight: 1608,
            targetFPS: .x2,
            maxInterpolatedFrames: 1,
            screenMaxLongSide: 2388,
            screenMaxShortSide: 1668
        )
        XCTAssertGreaterThanOrEqual(widescreenPlan.count, 2)
        XCTAssertEqual(widescreenPlan[0].width, 1920)
        XCTAssertEqual(widescreenPlan[0].height, 1080)
        XCTAssertTrue(widescreenPlan[0].isLetterboxPadded)
        XCTAssertEqual(widescreenPlan[0].letterboxActiveWidth, 1920)
        XCTAssertEqual(widescreenPlan[0].letterboxActiveHeight, 804)
        XCTAssertEqual(widescreenPlan[1].width, 1280)
        XCTAssertEqual(widescreenPlan[1].height, 720)
        XCTAssertTrue(widescreenPlan[1].isLetterboxPadded)
        XCTAssertEqual(widescreenPlan[1].letterboxActiveWidth, 1280)
        XCTAssertEqual(widescreenPlan[1].letterboxActiveHeight, 536)

        let uhd16by9Plan = RemoteOpticalFlowBudgetPlanner.buildRemoteCandidatePlan(
            sourceWidth: 3840,
            sourceHeight: 2160,
            targetFPS: .x2,
            maxInterpolatedFrames: 1,
            screenMaxLongSide: 2388,
            screenMaxShortSide: 1668
        )
        XCTAssertGreaterThanOrEqual(uhd16by9Plan.count, 2)
        XCTAssertEqual(uhd16by9Plan[0].width, 1920)
        XCTAssertEqual(uhd16by9Plan[0].height, 1080)
        XCTAssertFalse(uhd16by9Plan[0].isLetterboxPadded)

        let baseParams = VideoEnhancementPlanner.parameters(for: .animation3D, strength: .strong)
        let downsampledBal = VideoEnhancementPlanner.postMetalFXBalancedParameters(
            base: baseParams,
            preset: .animation3D,
            outputFPS: 48.1,
            scaleRatio: 1.24,
            isDownsampledOpticalFlow: true
        )
        XCTAssertGreaterThanOrEqual(downsampledBal.casStrength, 0.42)
        XCTAssertGreaterThan(downsampledBal.deblurStrength, 0)

        let nativeBal = VideoEnhancementPlanner.postMetalFXBalancedParameters(
            base: baseParams,
            preset: .animation3D,
            outputFPS: 48.1,
            scaleRatio: 1.24,
            isDownsampledOpticalFlow: false
        )
        XCTAssertEqual(nativeBal.casStrength, 0)
        XCTAssertEqual(nativeBal.deblurStrength, 0)
    }

    func testCloudOfflineDownloaderFormatsProgressAndRejectsHLS() async {
        let known = CloudOfflineDownloader.formatProgressText(title: "Test.mkv", written: 512 * 1024 * 1024, expected: 1024 * 1024 * 1024)
        XCTAssertTrue(known.contains("50%"))
        XCTAssertTrue(known.contains("Test.mkv"))

        let unknown = CloudOfflineDownloader.formatProgressText(title: "Test.mkv", written: 10 * 1024 * 1024, expected: -1)
        XCTAssertTrue(unknown.contains("已下载"))

        let hlsStream = ResolvedPlaybackStream(
            url: URL(string: "https://example.com/master.m3u8")!,
            headers: [:],
            title: "HLS",
            qualityLabel: "原画",
            isHLS: true,
            alternatives: []
        )
        do {
            _ = try await CloudOfflineDownloader.downloadToSandbox(stream: hlsStream, suggestedFilename: "test.mp4")
            XCTFail("Expected HLS offline download to throw")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("HLS"))
        }
    }
}
