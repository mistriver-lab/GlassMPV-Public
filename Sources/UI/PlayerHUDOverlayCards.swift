import SwiftUI

/// 播放器状态胶囊、流通知、续播提示、加载/缓冲与错误横幅（独立观察 optical / coordinator）
struct PlayerStatusOverlayLayer: View {
    @ObservedObject var coordinator: PlayerCoordinator
    @ObservedObject var optical: OpticalFlowPlayerController
    let showHUD: Bool
    let showStatsHUD: Bool

    var body: some View {
        ZStack {
            if optical.qualityCompareMode != .off {
                VStack {
                    Button {
                        coordinator.setQualityCompareMode(.off)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: optical.qualityCompareMode == .split ? "rectangle.split.2x1" : "eye")
                            Text(optical.qualityCompareMode == .split ? "左 原画 ｜ 右 增强 · 点击退出分屏" : "全屏原画对比中 · 点击恢复增强")
                        }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white))
                    }
                    .buttonStyle(PlayerChipButtonStyle())
                    .padding(.top, showHUD ? 62 : 14)
                    Spacer()
                }
            }

            let topBannerOffset = PlayerOverlayLayoutPolicy.topBannerPaddingTop(
                showHUD: showHUD,
                showStatsHUD: showStatsHUD
            )

            if let notice = coordinator.streamNoticeText, coordinator.resumeToastText == nil {
                VStack {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                        Text(notice)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.black.opacity(0.78)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.8))
                    .padding(.top, topBannerOffset)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if let toast = coordinator.resumeToastText, optical.presentedFrameCount > 0 {
                VStack {
                    HStack(spacing: 10) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                        Text(toast)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                        Button("从头播放") {
                            coordinator.seek(to: 0)
                            coordinator.resumeToastText = nil
                        }
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.black.opacity(0.75)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.8))
                    .padding(.top, topBannerOffset)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if let loadingMessage = PlayerOverlayLayoutPolicy.activeCenterLoadingMessage(
                isImportingFile: coordinator.isImportingFile,
                isResolvingHistoryResume: coordinator.isResolvingHistoryResume,
                hasActiveURL: coordinator.currentURL != nil,
                hasError: optical.errorMessage != nil,
                isLoadingPipeline: optical.isLoadingPipeline,
                presentedFrameCount: optical.presentedFrameCount,
                pipelineStatusText: optical.pipelineStatusText
            ) {
                loadingStatusPill(
                    PlayerOverlayLayoutPolicy.loadingMessageWithSpeed(
                        baseMessage: loadingMessage,
                        networkBytesPerSecond: optical.networkBytesPerSecond
                    )
                )
            } else if coordinator.currentURL != nil,
                      let bufferingText = PlayerOverlayLayoutPolicy.activeBufferingBannerText(
                        isRemoteBuffering: optical.isRemoteBuffering,
                        isLoadingPipeline: optical.isLoadingPipeline,
                        hasError: optical.errorMessage != nil,
                        networkBytesPerSecond: optical.networkBytesPerSecond
                      ) {
                BufferingSpeedPill(text: bufferingText)
                    .transition(.opacity)
            }

            if let error = optical.errorMessage {
                playbackErrorBanner(error)
            }
        }
    }

    private func loadingStatusPill(_ state: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(state)
                .font(.caption.monospacedDigit().weight(.medium))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
    }

    private func playbackErrorBanner(_ message: String) -> some View {
        let alternateVariant = coordinator.orderedStreamVariantsForPicker.first { !coordinator.isCurrentStreamVariant($0) }
        let hasCloudRefresh = coordinator.activeMediaRequest?.cloudItem != nil

        return VStack(spacing: 12) {
            Label("播放遇到异常", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.yellow)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if alternateVariant != nil || hasCloudRefresh {
                HStack(spacing: 10) {
                    if let alt = alternateVariant {
                        Button {
                            coordinator.switchStreamVariant(alt)
                        } label: {
                            Text("切换 \(alt.label)")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.tint(.white).interactive(), in: .capsule)
                    }

                    if hasCloudRefresh {
                        Button {
                            coordinator.reResolveCurrentCloudStream(preferTranscode: false)
                        } label: {
                            Text("刷新直链重试")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                }
            }

            HStack(spacing: 10) {
                if coordinator.interpolationMode != .off {
                    Button {
                        coordinator.retryWithoutInterpolation()
                    } label: {
                        Text("原帧率直通重试")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(
                        alternateVariant == nil
                            ? .regular.tint(.white).interactive()
                            : .regular.interactive(),
                        in: .capsule
                    )
                }

                Button {
                    coordinator.closeToHome()
                } label: {
                    Text("返回")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
        }
        .padding(20)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .padding()
    }
}

/// 跳过片头与即将播放下一集浮层卡片（独立吸收 currentTime 更新，零阴影描边）
struct PlayerEpisodeOverlayCards: View {
    @ObservedObject var optical: OpticalFlowPlayerController
    @ObservedObject var coordinator: PlayerCoordinator
    @ObservedObject var preferencesStore: UserPreferencesStore
    @Binding var dismissedSkipIntro: Bool
    @Binding var dismissedUpNext: Bool
    let showHUD: Bool
    let hasOpenBottomDrawer: Bool

    var body: some View {
        ZStack {
            skipIntroOverlayCard
            upNextEpisodeOverlayCard
        }
    }

    @ViewBuilder
    private var skipIntroOverlayCard: some View {
        let introSec = coordinator.currentFolderIntroSeconds
        if introSec >= 15,
           !dismissedSkipIntro,
           optical.currentTime >= 1.5,
           optical.currentTime < Double(introSec) - 2.0,
           (optical.duration <= 0 || Double(introSec) < optical.duration - 10.0),
           (coordinator.activePlaylist.count > 1 || coordinator.activeMediaRequest?.cloudItem != nil) {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    HStack(spacing: 8) {
                        Button {
                            coordinator.skipIntro()
                            dismissedSkipIntro = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "forward.end.fill")
                                    .font(.caption.weight(.bold))
                                Text("跳过片头 · \(WatchHistoryEntry.formatClock(Double(introSec)))")
                                    .font(.caption.monospacedDigit().weight(.bold))
                            }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(Color.white.opacity(0.94)))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8))
                        }
                        .buttonStyle(PlayerChipButtonStyle())

                        Button {
                            dismissedSkipIntro = true
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white.opacity(0.85))
                                .frame(width: 28, height: 28)
                                .background(Color.black.opacity(0.58), in: Circle())
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8))
                        }
                        .buttonStyle(PlayerChipButtonStyle())
                    }
                    .padding(.trailing, 20)
                    .padding(.bottom, PlayerOverlayLayoutPolicy.bottomRightCardBottomPadding(showHUD: showHUD, hasBottomDrawer: hasOpenBottomDrawer))
                }
            }
            .transition(.opacity.combined(with: .offset(x: 24)))
        }
    }

    @ViewBuilder
    private var upNextEpisodeOverlayCard: some View {
        let duration = optical.duration
        let remaining = max(0, duration - optical.currentTime)
        if let nextItem = coordinator.nextEpisodeItem,
           !coordinator.isLooping,
           preferencesStore.autoShowUpNextCard,
           !dismissedUpNext,
           duration > 30,
           remaining <= 15.0,
           remaining > 0.5 {
            VStack {
                Spacer()
                HStack {
                    Spacer()
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("即将播放下一集 · \(Int(ceil(remaining)))s")
                                .font(.caption2.monospacedDigit().weight(.bold))
                                .foregroundStyle(.white)
                            Text(nextItem.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: 190, alignment: .leading)

                        Button {
                            coordinator.playNextEpisode()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "play.fill")
                                    .font(.caption2.weight(.bold))
                                Text("立即播放")
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.white))
                        }
                        .buttonStyle(PlayerChipButtonStyle())

                        Button {
                            dismissedUpNext = true
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white.opacity(0.8))
                                .frame(width: 26, height: 26)
                                .background(Color.white.opacity(0.14), in: Circle())
                        }
                        .buttonStyle(PlayerChipButtonStyle())
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color.black.opacity(0.82))
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.8)
                            )
                    )
                    .padding(.trailing, 20)
                    .padding(.bottom, PlayerOverlayLayoutPolicy.bottomRightCardBottomPadding(showHUD: showHUD, hasBottomDrawer: hasOpenBottomDrawer))
                }
            }
            .transition(.opacity.combined(with: .offset(x: 24)))
        }
    }
}

struct PlayerNoHUDCenterPlayButton: View {
    @ObservedObject var optical: OpticalFlowPlayerController
    let coordinator: PlayerCoordinator
    let lightweightHUD: Bool

    var body: some View {
        if optical.isPaused && !optical.isLoadingPipeline && optical.errorMessage == nil && optical.presentedFrameCount > 0 {
            Button {
                PlayerHaptics.light()
                coordinator.togglePlayPause()
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white)
                    .offset(x: 2)
                    .frame(width: 72, height: 72)
                    .playerGlass(lightweight: lightweightHUD, in: Circle(), fillOpacity: 0.52)
                    .padding(8)
                    .contentShape(Circle())
            }
            .buttonStyle(PlayerChipButtonStyle())
            .contentShape(Circle())
            .transition(.opacity)
            .accessibilityLabel("继续播放")
        }
    }
}
