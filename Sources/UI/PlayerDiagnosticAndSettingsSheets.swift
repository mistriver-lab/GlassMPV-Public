import SwiftUI
import UIKit

// MARK: - Optical Flow & Playback Settings Sheet

struct EnhancementControlSheet: View {
    @ObservedObject var coordinator: PlayerCoordinator
    @ObservedObject private var optical: OpticalFlowPlayerController
    @Environment(\.dismiss) private var dismiss

    init(coordinator: PlayerCoordinator) {
        self.coordinator = coordinator
        self._optical = ObservedObject(wrappedValue: coordinator.opticalFlowController)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("光流补帧目标帧率（实时热切换）") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("当前模式")
                            Spacer()
                            Text(coordinator.interpolationMode == .vtOpticalFlow ? "光流 \(optical.targetSummaryBadge)" : "原帧率直通")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.cyan)
                        }

                        FrameRatePresetStrip(
                            coordinator: coordinator,
                            optical: optical,
                            compact: false
                        )

                        Text("自动匹配片源帧率与 ProMotion 物理锁频（48Hz / 60Hz / 120Hz）；支持播放中三缓冲并发与 4K 超分协同，点选卡片立即原地热切换，无需重建音频。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)

                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("补帧内核", value: InterpolationEnginePreference.aneNeural.shortBadge)

                        Text("统一由 Apple ANE 神经网络插帧 + 硬件超分驱动（零撕裂优先；已下线易撕裂的 4K 粗网格 GPU 光流）。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)

                    if optical.activeBackendLabel != "--" {
                        LabeledContent("运行后端", value: "\(optical.activeBackendLabel) (\(String(format: "%.1f", optical.actualOutputFPS)) fps)")
                    }
                    if coordinator.currentURL != nil, !optical.isFFmpegStream, PlaybackBackendRouter.isFFmpegKitAvailable {
                        Button {
                            dismiss()
                            optical.upgradeCurrentStreamToFFmpeg(reason: "用户手动切换至 FFmpeg 解封装内核")
                        } label: {
                            Label("切换至 FFmpeg 内核重播当前视频（多音轨 / 内封 ASS·PGS 字幕）", systemImage: "film.stack")
                                .font(.caption)
                                .foregroundStyle(.cyan)
                        }
                    }

                    if let gatedReason = coordinator.superResolutionDisabledReason {
                        Label(gatedReason, systemImage: "4k.tv.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                Section("实时 GPU 画质增强（假 4K 去糊 + MetalFX 低清超分）") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("当前画质")
                            Spacer()
                            Text(optical.activeQualityPipelineLabel)
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.purple)
                        }

                        QualityPresetStrip(
                            coordinator: coordinator,
                            optical: optical,
                            compact: false
                        )

                        Text(coordinator.videoEnhancementPreset.detailDescription)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                Section("画质与播放开关") {
                    Toggle("杜比视界 / HDR 峰值亮度 (EDR)", isOn: Binding(
                        get: { coordinator.isEDREnabled },
                        set: { coordinator.setEDREnabled($0) }
                    ))

                    Toggle("画面铺满全屏 (裁剪黑边)", isOn: Binding(
                        get: { coordinator.isAspectFill },
                        set: { coordinator.setAspectFill($0) }
                    ))

                    Toggle("播完自动循环重播", isOn: Binding(
                        get: { coordinator.isLooping },
                        set: { coordinator.setLooping($0) }
                    ))
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color(red: 0.06, green: 0.07, blue: 0.10).ignoresSafeArea())
            .navigationTitle("播控与画质设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

struct ReleaseNotesSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("当前版本") {
                    LabeledContent("GlassMPV", value: AppReleaseInfo.displayVersion)
                }

                ForEach(AppReleaseInfo.changelog) { entry in
                    Section("\(entry.version) · \(entry.date)") {
                        ForEach(entry.highlights, id: \.self) { item in
                            Label(item, systemImage: "sparkles")
                                .font(.caption)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color(red: 0.06, green: 0.07, blue: 0.10).ignoresSafeArea())
            .navigationTitle("版本与更新日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

struct DiagnosticLogSheet: View {
    @ObservedObject var coordinator: PlayerCoordinator
    @ObservedObject private var optical: OpticalFlowPlayerController
    @Environment(\.dismiss) private var dismiss
    @State private var copiedFeedback: Bool = false
    @State private var exportedFeedback: Bool = false
    @State private var snapshotExportedFeedback: Bool = false
    @State private var crashCopiedFeedback: Bool = false
    @State private var crashExportedFeedback: Bool = false
    @State private var exportErrorMessage: String?

    init(coordinator: PlayerCoordinator) {
        self.coordinator = coordinator
        self._optical = ObservedObject(wrappedValue: coordinator.opticalFlowController)
    }

    var body: some View {
        NavigationStack {
            List {
                if let crashText = coordinator.latestCrashReportText() {
                    Section("🚨 闪退黑匣子日志") {
                        Text(coordinator.pendingCrashSummary.isEmpty ? "已保留上次异常终止诊断日志（支持「文件」App → GlassMPV/CrashLogs 查看）" : coordinator.pendingCrashSummary)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .textSelection(.enabled)

                        Button {
                            UIPasteboard.general.string = crashText
                            crashCopiedFeedback = true
                        } label: {
                            Label(
                                crashCopiedFeedback ? "已复制闪退黑匣子日志" : "一键复制闪退黑匣子",
                                systemImage: crashCopiedFeedback ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                            )
                            .foregroundStyle(.red)
                        }

                        Button {
                            exportErrorMessage = nil
                            do {
                                let fileURL = try DiagnosticLogExporter.writeLogFile(content: crashText)
                                NativeShareSheetPresenter.present(fileURL: fileURL) { err in
                                    exportErrorMessage = err
                                }
                                crashExportedFeedback = true
                            } catch {
                                exportErrorMessage = "导出闪退日志失败：\(error.localizedDescription)"
                            }
                        } label: {
                            Label(
                                crashExportedFeedback ? "已生成闪退日志 (.txt)" : "导出闪退日志 (.txt)",
                                systemImage: crashExportedFeedback ? "checkmark.circle.fill" : "square.and.arrow.up"
                            )
                        }

                        if coordinator.hasPendingCrashReport {
                            Button {
                                coordinator.dismissCrashReportBanner()
                            } label: {
                                Label("已读并隐藏首页提醒", systemImage: "eye.slash")
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Button(role: .destructive) {
                            coordinator.clearArchivedCrashReports()
                        } label: {
                            Label("清空历史闪退档案", systemImage: "trash")
                        }
                    }
                }

                Section("核心运行状态") {
                    let activeW = coordinator.activeVideoWidth
                    let activeH = coordinator.activeVideoHeight
                    let activeState = optical.isPaused ? "已暂停" : "播放中"
                    let verdict = coordinator.currentInterpolationVerdict

                    LabeledContent("补帧模式", value: coordinator.interpolationMode.rawValue)
                    LabeledContent("运行阶段", value: activeState)
                    LabeledContent("补帧生效判定", value: verdict.shortLabel)
                    Text(verdict.detailText)
                        .font(.caption2)
                        .foregroundStyle(verdict.isEffective ? .green : .secondary)
                    LabeledContent("视频分辨率", value: activeW > 0 ? "\(activeW)×\(activeH)" : "暂无")
                    if !coordinator.hudMetrics.resolutionChainSummary.isEmpty {
                        LabeledContent("超分链路", value: coordinator.hudMetrics.resolutionChainSummary)
                    }
                    LabeledContent("色深 / HDR", value: "\(optical.bitDepthLabel) · \(optical.hdrLabel) (EDR=\(coordinator.isEDREnabled ? "开" : "关"))")
                    LabeledContent("帧率 (源/输出)", value: "\(String(format: "%.1f", optical.sourceFPS)) / \(String(format: "%.1f", optical.actualOutputFPS)) fps")
                    LabeledContent("设备温度状态", value: ThermalLevel(state: coordinator.thermalState).rawValue)
                    LabeledContent(
                        "解码器 / 后端",
                        value: "\(optical.videoCodec.isEmpty ? "-" : optical.videoCodec) / \(optical.activeBackendLabel) (\(optical.clockSourceLabel))"
                    )
                    LabeledContent(
                        "ANE 光流计数",
                        value: "目标 \(optical.targetSummaryBadge) · 补帧 \(optical.interpolatedFrameCount) / 跳过 \(optical.skippedInterpolationCount) / 失败 \(optical.failedInterpolationCount) / 送显 \(optical.presentedFrameCount) / \(String(format: "%.1f", optical.averageInterpolationMs))ms"
                    )
                    if let currentURL = coordinator.currentURL {
                        LabeledContent("当前片源", value: currentURL.lastPathComponent)
                    }
                    if let optErr = optical.errorMessage ?? optical.lastInterpolationError {
                        Text("最近异常：\(optErr)")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                    }
                }

                Section("诊断操作") {
                    Button {
                        coordinator.runHardwareSelfTestSuite()
                    } label: {
                        HStack {
                            Label(
                                coordinator.isRunningHardwareSelfTest ? "正在执行真机 9 项硬件自测..." : "一键运行真机 9 项硬件自测",
                                systemImage: "cpu"
                            )
                            if coordinator.isRunningHardwareSelfTest {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(coordinator.isRunningHardwareSelfTest)

                    Button {
                        coordinator.retryWithoutInterpolation()
                        dismiss()
                    } label: {
                        Label("切换为原帧率硬解直通播放", systemImage: "arrow.counterclockwise")
                    }

                    Button {
                        UIPasteboard.general.string = buildFullDiagnosticReport()
                        copiedFeedback = true
                    } label: {
                        Label(
                            copiedFeedback ? "已复制完整运行日志" : "一键复制完整运行日志",
                            systemImage: copiedFeedback ? "checkmark.circle.fill" : "doc.on.doc"
                        )
                    }

                    Button {
                        exportErrorMessage = nil
                        do {
                            let fileURL = try DiagnosticLogExporter.writeLogFile(content: buildFullDiagnosticReport())
                            NativeShareSheetPresenter.present(fileURL: fileURL) { err in
                                exportErrorMessage = err
                            }
                            exportedFeedback = true
                        } catch {
                            exportErrorMessage = "写入日志文件失败：\(error.localizedDescription)"
                        }
                    } label: {
                        Label(
                            exportedFeedback ? "已生成 .txt 诊断日志" : "导出诊断日志 (.txt)",
                            systemImage: exportedFeedback ? "checkmark.circle.fill" : "square.and.arrow.up"
                        )
                    }

                    Button {
                        exportErrorMessage = nil
                        do {
                            let pngURL = try coordinator.exportCurrentFrameDiagnosticQuadPNG()
                            NativeShareSheetPresenter.present(fileURL: pngURL) { err in
                                exportErrorMessage = err
                            }
                            snapshotExportedFeedback = true
                        } catch {
                            exportErrorMessage = error.localizedDescription
                        }
                    } label: {
                        Label(
                            snapshotExportedFeedback ? "已生成四宫格帧对比图 (.png)" : "抓拍当前帧四宫格诊断图 (.png)",
                            systemImage: snapshotExportedFeedback ? "checkmark.circle.fill" : "camera.viewfinder"
                        )
                    }

                    if let exportErrorMessage {
                        Text(exportErrorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                if let hwReport = coordinator.latestHardwareSelfTestReport {
                    Section("真机 \(hwReport.items.count) 项硬件与着色器实测（\(hwReport.passedCount)/\(hwReport.items.count) PASS）") {
                        ForEach(hwReport.items) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Image(systemName: item.passed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                        .foregroundStyle(item.passed ? .green : .red)
                                    Text(item.name)
                                        .font(.caption.weight(.semibold))
                                    Spacer()
                                    Text(String(format: "%.1fms", item.elapsedMs))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Text(item.detail)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("运行期黑匣子采样（最近 \(coordinator.runtimeTimeline.count) 条，停播保留）") {
                    if coordinator.runtimeTimeline.isEmpty {
                        Text("暂无运行期采样（播放视频后每 2 秒自动采集，返回主界面后依然保留）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(coordinator.runtimeTimeline.suffix(30).reversed())) { sample in
                            Text(sample.formatLogLine())
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }

                Section("界面交互与开关审计（最近 \(coordinator.uiAuditLogs.count) 条）") {
                    if coordinator.uiAuditLogs.isEmpty {
                        Text("暂无开关切换审计记录")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(coordinator.uiAuditLogs.suffix(30).reversed().enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }

                Section("ANE 光流核日志（最近 \(optical.diagnosticLogs.count) 条）") {
                    if optical.diagnosticLogs.isEmpty {
                        Text("暂无光流核日志（打开视频后将自动采集）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(Array(optical.diagnosticLogs.reversed().enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color(red: 0.06, green: 0.07, blue: 0.10).ignoresSafeArea())
            .onAppear {
                coordinator.runRealDeviceSelfCheck()
            }
            .navigationTitle("运行日志中心")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func buildFullDiagnosticReport() -> String {
        coordinator.exportDiagnosticReportText(includePersistedFallback: true)
    }
}
