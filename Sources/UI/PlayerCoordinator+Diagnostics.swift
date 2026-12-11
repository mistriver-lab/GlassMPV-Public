import Foundation
import UIKit

@MainActor
extension PlayerCoordinator {
    var currentInterpolationVerdict: InterpolationVerdict {
        InterpolationVerdict.evaluateANE(
            isEnabled: interpolationMode == .vtOpticalFlow,
            interpolatedCount: opticalFlowController.interpolatedFrameCount,
            failedCount: opticalFlowController.failedInterpolationCount,
            presentedCount: opticalFlowController.presentedFrameCount,
            actualOutputFPS: opticalFlowController.actualOutputFPS,
            sourceFPS: opticalFlowController.sourceFPS,
            errorMessage: opticalFlowController.errorMessage ?? opticalFlowController.lastInterpolationError,
            targetLabel: opticalFlowController.targetSummaryBadge,
            isSpeedBypassed: opticalFlowController.isSpeedBypassingOpticalFlow,
            playbackSpeed: Double(opticalFlowController.playbackSpeed)
        )
    }

    func startRuntimeTelemetrySampling() {
        telemetryLoopToken.task?.cancel()
        updateBlackboxSessionMarker(memMB: DeviceDiagnosticsSampler.currentMemoryFootprintMB(), syncFlush: true)
        let loopTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, self.currentURL != nil else { break }
                self.captureRuntimeTelemetrySample()
                self.syncNowPlayingInfo()
            }
        }
        telemetryLoopToken.task = loopTask
    }

    func stopRuntimeTelemetrySampling() {
        telemetryLoopToken.task?.cancel()
        telemetryLoopToken.task = nil
    }

    func captureRuntimeTelemetrySample() {
        opticalFlowController.flushPublishedTelemetryIfNeeded(force: true)
        let verdict = currentInterpolationVerdict
        let metrics = hudMetrics
        let memMB = DeviceDiagnosticsSampler.currentMemoryFootprintMB()
        let sample = RuntimeTelemetrySample(
            playbackState: opticalFlowController.isPaused ? "已暂停" : "播放中",
            mediaTime: activeCurrentTime,
            width: metrics.width,
            height: metrics.height,
            sourceFPS: metrics.sourceFPS,
            outputFPS: metrics.outputFPS,
            droppedFrames: metrics.droppedFrames,
            aneInterpolated: opticalFlowController.interpolatedFrameCount,
            aneSkipped: opticalFlowController.skippedInterpolationCount,
            aneFailed: opticalFlowController.failedInterpolationCount,
            anePresented: opticalFlowController.presentedFrameCount,
            aneAvgMs: opticalFlowController.averageInterpolationMs,
            aneTargetFPS: interpolationMode == .vtOpticalFlow ? opticalFlowController.targetSummaryBadge : "原帧率",
            aneBackend: opticalFlowController.activeBackendLabel,
            aneQueueDepth: opticalFlowController.currentQueueDepthSnapshot(),
            avDeltaMs: opticalFlowController.latestAVDeltaMs,
            memoryFootprintMB: memMB,
            sceneCuts: opticalFlowController.sceneCutCount,
            flowAnomalies: opticalFlowController.flowAnomalyCount,
            bufferStalls: opticalFlowController.bufferStallCount,
            verdictLabel: verdict.shortLabel,
            thermalLevel: ThermalLevel(state: thermalState)
        )
        runtimeTimeline.append(sample)
        if runtimeTimeline.count > 500 {
            runtimeTimeline.removeFirst(runtimeTimeline.count - 500)
        }
        if currentURL != nil {
            lastSessionSummary = buildCurrentSessionSummary()
            CrashBlackboxRecorder.shared.record(category: "telemetry", message: sample.formatLogLine())
            updateBlackboxSessionMarker(memMB: memMB)
            persistLastSessionReport()
            if runtimeTimeline.count == 1 || runtimeTimeline.count % 3 == 0 {
                saveWatchProgressNow()
            }
        }
    }

    func persistLastSessionReport() {
        let content = exportDiagnosticReportText(includePersistedFallback: false)
        try? content.write(to: Self.persistedLastReportURL, atomically: true, encoding: .utf8)
    }

    func exportDiagnosticReportText(includePersistedFallback: Bool) -> String {
        if currentURL != nil || selfCheckReport.isEmpty {
            runRealDeviceSelfCheck()
        }
        let maxScreenFPS = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen.maximumFramesPerSecond ?? 60
        let deviceInfo = DeviceDiagnosticsSampler.deviceSummaryLine(maxScreenFPS: maxScreenFPS)

        let summary: SessionDiagnosticSummary
        var extraTelemetry: [String] = []
        if currentURL != nil {
            summary = buildCurrentSessionSummary()
        } else if let cached = lastSessionSummary {
            summary = cached
            extraTelemetry.append("Snapshot Source: last-session (cached before closeToHome)")
        } else {
            summary = buildCurrentSessionSummary()
        }

        let activeShaderHealth: String
        if currentURL == nil, let cached = lastSessionSummary, !cached.shaderHealthSummary.isEmpty {
            activeShaderHealth = cached.shaderHealthSummary
        } else {
            activeShaderHealth = opticalFlowController.shaderHealthSummary
        }

        var report = DiagnosticLogExporter.buildReport(
            version: AppReleaseInfo.displayVersion,
            deviceInfo: deviceInfo,
            engineName: summary.engineName,
            playbackState: summary.playbackState,
            resolution: summary.resolution,
            fpsSummary: summary.fpsSummary,
            decoderSummary: summary.decoderSummary,
            is4KGated: summary.is4KGated,
            telemetrySummary: summary.telemetrySummary + extraTelemetry,
            runtimeTimeline: runtimeTimeline.map { $0.formatLogLine() },
            uiAuditLogs: uiAuditLogs,
            selfCheck: selfCheckReport,
            hardwareSelfTest: latestHardwareSelfTestReport?.formattedText ?? "",
            proxyTelemetry: "\(activeShaderHealth) | proxy: \(LocalHTTPStreamProxy.shared.proxyDiagnosticSummary())",
            opticalLogs: opticalFlowController.diagnosticLogs
        )

        if includePersistedFallback,
           currentURL == nil,
           lastSessionSummary == nil,
           runtimeTimeline.isEmpty,
           let persisted = try? String(contentsOf: Self.persistedLastReportURL, encoding: .utf8),
           !persisted.isEmpty {
            report += "\n\n--- Previous Session Backup (Before Relaunch) ---\n\(persisted)"
        }
        if includePersistedFallback {
            appendCrashBlackboxSectionIfAvailable(to: &report)
        }
        return report
    }

    private func currentOpticalSelfCheckStatus() -> String {
        "\(opticalFlowController.capabilityDescription) | 模式=\(interpolationMode.rawValue) | 画质=\(videoEnhancementPreset.rawValue)(\(opticalFlowController.activeQualityPipelineLabel)) | HDR=\(opticalFlowController.hdrLabel)(EDR=\(isEDREnabled ? "ON" : "OFF")) | 目标=\(opticalFlowController.targetSummaryBadge) | 后端=\(opticalFlowController.activeBackendLabel) | 时钟=\(opticalFlowController.clockSourceLabel) | 补帧=\(opticalFlowController.interpolatedFrameCount) | 跳帧追赶=\(opticalFlowController.skippedInterpolationCount) | 失败=\(opticalFlowController.failedInterpolationCount) | 送显=\(opticalFlowController.presentedFrameCount) | 平均耗时=\(String(format: "%.1f", opticalFlowController.averageInterpolationMs))ms | 实测FPS=\(String(format: "%.1f", opticalFlowController.actualOutputFPS)) | err=\(opticalFlowController.errorMessage ?? opticalFlowController.lastInterpolationError ?? "none")"
    }

    func buildCurrentSessionSummary() -> SessionDiagnosticSummary {
        let metrics = hudMetrics
        let resolution = (metrics.width > 0 && metrics.height > 0)
            ? "\(metrics.width)×\(metrics.height)"
            : "暂无"
        let stateText = opticalFlowController.isPaused ? "已暂停" : "播放中"
        let verdict = currentInterpolationVerdict
        let engineLabel = interpolationMode == .vtOpticalFlow ? "ANE 光流核" : "原生硬解直通"
        let telemetrySummary = [
            "Interpolation Verdict: \(verdict.shortLabel) | \(verdict.detailText)",
            "HDR/EDR: \(metrics.hdrTag) (edr=\(isEDREnabled ? "ON" : "OFF"), active=\(metrics.isHDRActive ? "YES" : "NO")) | Fill=\(isAspectFill ? "Fill" : "Fit") | Loop=\(isLooping ? "ON" : "OFF")",
            "ANE Target: \(opticalFlowController.targetSummaryBadge) (requested=\(opticalFlowController.requestedTargetFPS.shortBadge), effective=\(opticalFlowController.effectiveTargetFPS.shortBadge)) | Engine Preference: \(interpolationEnginePreference.shortBadge) | ANE Backend: \(opticalFlowController.activeBackendLabel) | Clock: \(opticalFlowController.clockSourceLabel) | spatial2x=\(opticalFlowController.enableSpatial2xUpscale ? "ON" : "OFF")",
            "Resolution Chain: \(metrics.resolutionChainSummary.isEmpty ? resolution : metrics.resolutionChainSummary)",
            "Quality Enhance: \(videoEnhancementPreset.rawValue) (\(videoEnhancementStrength.rawValue)) -> \(opticalFlowController.activeQualityPipelineLabel) | avgMs=\(String(format: "%.2f", opticalFlowController.averageQualityEnhanceMs))",
            "ANE Counters: interpolated=\(opticalFlowController.interpolatedFrameCount) | skipped=\(opticalFlowController.skippedInterpolationCount) | failed=\(opticalFlowController.failedInterpolationCount) | presented=\(opticalFlowController.presentedFrameCount) | avgMs=\(String(format: "%.1f", opticalFlowController.averageInterpolationMs)) | actualFPS=\(String(format: "%.1f", opticalFlowController.actualOutputFPS)) | queueDepth=\(opticalFlowController.currentQueueDepthSnapshot()) | avDelta=\(opticalFlowController.latestAVDeltaMs.map { String(format: "%+.1fms", $0) } ?? "--") | cuts=\(opticalFlowController.sceneCutCount) (flash=\(opticalFlowController.flashBypassCount), collapse=\(opticalFlowController.flowCollapseCount)) | flowAnom=\(opticalFlowController.flowAnomalyCount) (peakOutlier=\(String(format: "%.1f%%", opticalFlowController.peakOutlierRatio * 100)), peakFbBad=\(String(format: "%.1f%%", opticalFlowController.peakFBInconsistentRatio * 100))) | drop(late=\(opticalFlowController.dropLateCount),busy=\(opticalFlowController.dropBusyCount),in=\(opticalFlowController.dropInputOverflowCount),qfull=\(opticalFlowController.dropQueueOverflowCount)) | bufStalls=\(opticalFlowController.bufferStallCount)"
        ]
        return SessionDiagnosticSummary(
            capturedAt: Date(),
            engineName: engineLabel,
            playbackState: stateText,
            resolution: resolution,
            fpsSummary: metrics.fpsSummary,
            decoderSummary: "\(metrics.codec) / \(metrics.decoderBadge)",
            is4KGated: isSuperResolutionDisabledBy4K,
            telemetrySummary: telemetrySummary,
            mediaFilename: currentURL?.lastPathComponent ?? "",
            shaderHealthSummary: opticalFlowController.shaderHealthSummary,
            opticalStatusSummary: currentOpticalSelfCheckStatus()
        )
    }

    func retryWithoutInterpolation() {
        let resumeTime = opticalFlowController.currentTime > 0 ? opticalFlowController.currentTime : pendingSeekSeconds
        interpolationMode = .off
        vtSpatial2x = false
        opticalFlowController.clearError()
        recordUISwitch("retryWithoutInterpolation -> 原帧率直通")
        if currentURL != nil {
            startPlayback(seekTo: resumeTime, autoPlay: true)
        }
    }

    func runRealDeviceSelfCheck() {
        let verdict = currentInterpolationVerdict
        let maxScreenFPS = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen.maximumFramesPerSecond ?? 60

        let importCheck: String = {
            do {
                try FileManager.default.createDirectory(
                    at: LocalMediaImporter.importsDirectory,
                    withIntermediateDirectories: true
                )
                let currentReadable = currentURL.map {
                    $0.isFileURL ? FileManager.default.isReadableFile(atPath: $0.path(percentEncoded: false)) : true
                } ?? true
                return "PASS (沙盒导入目录可写, 当前片源可读=\(currentReadable))"
            } catch {
                return "FAIL (\(error.localizedDescription))"
            }
        }()

        let opticalStatus: String = {
            if currentURL == nil, let cached = lastSessionSummary, !cached.opticalStatusSummary.isEmpty {
                return "已停播(上次会话) | \(cached.opticalStatusSummary)"
            }
            return currentOpticalSelfCheckStatus()
        }()

        let effective4KGated = (currentURL == nil ? lastSessionSummary?.is4KGated : nil) ?? isSuperResolutionDisabledBy4K
        let gateStatus = effective4KGated ? "已触发4K禁超分" : "允许2×空间超分"
        let headerVerdictText: String = {
            if currentURL == nil, let cached = lastSessionSummary {
                return "已停播(上次会话: \(cached.resolution) | \(cached.fpsSummary))"
            }
            return "\(verdict.shortLabel) (\(verdict.detailText))"
        }()
        let reportedShaderHealth: String = {
            if currentURL == nil, let cached = lastSessionSummary, !cached.shaderHealthSummary.isEmpty {
                return cached.shaderHealthSummary
            }
            return opticalFlowController.shaderHealthSummary
        }()
        var lines = [
            "=== GlassMPV 运行状态摘要 ===",
            "版本: \(AppReleaseInfo.displayVersion) | 模式: \(interpolationMode.rawValue) | 4K超分门控: \(gateStatus) | 补帧判定: \(headerVerdictText)",
            "1. 屏幕 ProMotion 上限: \(maxScreenFPS) Hz \(maxScreenFPS >= 120 ? "(PASS)" : "(非120Hz)")",
            "2. 本地/相册导入沙盒通道: \(importCheck)",
            "3. ANE 光流与硬解直通核: \(opticalStatus)",
            "4. 着色器与渲染管线: \(reportedShaderHealth)",
            "5. 本地代理遥测: \(LocalHTTPStreamProxy.shared.proxyDiagnosticSummary())",
            "6. 黑匣子采样: 共 \(runtimeTimeline.count) 条（最近判定=\(runtimeTimeline.last?.verdictLabel ?? "无")）"
        ]
        if currentURL == nil, let cached = lastSessionSummary {
            lines.append("[上次会话缓存] \(cached.mediaFilename) | \(cached.resolution) | \(cached.fpsSummary) | \(cached.decoderSummary)")
            if let lastLine = cached.telemetrySummary.last {
                lines.append("[上次会话计数] \(lastLine)")
            }
        }
        if let hwReport = latestHardwareSelfTestReport {
            lines.append("[真机\(hwReport.items.count)项硬件自测] \(hwReport.passedCount)/\(hwReport.items.count) PASS")
        }
        selfCheckReport = lines.joined(separator: "\n")
    }

    func runHardwareSelfTestSuite() {
        guard !isRunningHardwareSelfTest else { return }
        isRunningHardwareSelfTest = true
        recordUISwitch("runHardwareSelfTestSuite")
        Task { @MainActor [weak self] in
            let report = await RealDeviceDiagnosticSuite.runAllChecks()
            guard let self else { return }
            self.latestHardwareSelfTestReport = report
            self.isRunningHardwareSelfTest = false
            self.runRealDeviceSelfCheck()
            self.opticalFlowController.appendLog("[diag] 真机\(report.items.count)项硬件自测完成: \(report.passedCount)/\(report.items.count) PASS")
        }
    }

    func exportCurrentFrameDiagnosticQuadPNG() throws -> URL {
        guard let data = opticalFlowController.captureCurrentFrameDiagnosticQuadPNG() else {
            throw NSError(
                domain: "GlassMPV.DiagnosticSnapshot",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "当前尚未捕获到已渲染的视频帧，请先播放视频后再抓拍诊断图。"]
            )
        }
        let url = try FlowDiagnosticSnapshotBuilder.writeSnapshotPNG(data: data)
        recordUISwitch("exportCurrentFrameDiagnosticQuadPNG (\(data.count) bytes)")
        return url
    }
}
