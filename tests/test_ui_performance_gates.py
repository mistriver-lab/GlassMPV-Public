from pathlib import Path
import re

ROOT = Path(__file__).resolve().parent.parent
UI_DIR = ROOT / "Sources" / "UI"


def test_player_root_does_not_observe_high_frequency_models():
    src = (UI_DIR / "LiquidGlassPlayerView.swift").read_text(encoding="utf-8")
    assert "@ObservedObject private var optical" not in src
    assert "@ObservedObject private var subtitleManager" not in src
    assert not re.search(r"showFPSPicker|showQualityPicker|showSpeedPicker", src)


def test_unified_settings_sheet_does_not_observe_optical():
    src = (UI_DIR / "PlayerUnifiedSettingsSheet.swift").read_text(encoding="utf-8")
    assert "@ObservedObject private var optical" not in src


def test_ui_sheets_use_system_liquid_glass_not_ultra_thin_material():
    for path in sorted(UI_DIR.glob("*.swift")):
        src = path.read_text(encoding="utf-8")
        assert "presentationBackground(.ultraThinMaterial)" not in src, f"Found ultraThinMaterial in {path.name}"


def test_player_motion_and_hud_components_contracts():
    motion_path = UI_DIR / "PlayerMotion.swift"
    assert motion_path.is_file()
    motion_src = motion_path.read_text(encoding="utf-8")
    for sym in ("enum PlayerMotion", "enum PlayerDrawer", "PlayerChipButtonStyle"):
        assert sym in motion_src, f"Missing {sym} in PlayerMotion.swift"

    hud_path = UI_DIR / "PlayerHUDComponents.swift"
    assert hud_path.is_file()
    hud_src = hud_path.read_text(encoding="utf-8")
    for sym in ("struct PlayerTimelineRow", "struct PlayerCenterTransportControls", "struct PlayerSubtitleLayer"):
        assert sym in hud_src, f"Missing {sym} in PlayerHUDComponents.swift"


def test_home_shell_uses_ios26_tab_and_detached_offline_scan():
    home_src = (UI_DIR / "InfuseHomeShellView.swift").read_text(encoding="utf-8")
    assert "Task.detached" in home_src
    assert "tabBarMinimizeBehavior" in home_src


def test_player_hud_has_zero_animated_shadows():
    for fname in ("LiquidGlassPlayerView.swift", "PlayerHUDComponents.swift", "PlayerHUDOverlayCards.swift"):
        src = (UI_DIR / fname).read_text(encoding="utf-8")
        assert ".shadow(" not in src, f"Found .shadow( in {fname}"


def test_settings_sheets_and_strips_avoid_high_freq_observed_object():
    strips = (UI_DIR / "PlayerControlStrips.swift").read_text(encoding="utf-8")
    assert "@ObservedObject var optical" not in strips
    assert "@ObservedObject var coordinator" not in strips

    unified = (UI_DIR / "PlayerUnifiedSettingsSheet.swift").read_text(encoding="utf-8")
    assert "@ObservedObject var coordinator" not in unified
    assert "@ObservedObject private var subtitleManager" not in unified
    assert "LabExperimentalSection" in unified

    sub_sheets = (UI_DIR / "PlayerLibraryAndSubtitleSheets.swift").read_text(encoding="utf-8")
    assert "struct SubtitleSettingsSections" in sub_sheets
    sub_section = sub_sheets.split("struct SubtitleSettingsSections", 1)[1].split("struct SubtitleControlSheet", 1)[0]
    assert "@ObservedObject var coordinator" not in sub_section
    assert "@ObservedObject var subtitleManager" not in sub_section


def test_lab_fallback_and_quark_directory_optimization_present():
    prefs = (ROOT / "Sources" / "Models" / "UserPreferencesStore.swift").read_text(encoding="utf-8")
    assert "labHighFPSLowResFallbackEnabled" in prefs
    assert "lastQuarkFolder" in prefs

    cloud = (UI_DIR / "CloudMediaLibraryView.swift").read_text(encoding="utf-8")
    assert "directoryCache" in cloud
    assert "lastQuarkFolder" in cloud


def test_zero_animated_shadows_and_system_sheet_glass_everywhere():
    for fname in ("CinemaPlayerComponents.swift", "PlayerControlDrawers.swift", "PlayerGestureOverlay.swift"):
        src = (UI_DIR / fname).read_text(encoding="utf-8")
        assert ".shadow(" not in src, f"Found .shadow( in {fname}"

    for path in sorted(UI_DIR.glob("*.swift")):
        src = path.read_text(encoding="utf-8")
        assert ".scrollContentBackground(.hidden)" not in src, f"Found .scrollContentBackground(.hidden) in {path.name}"

    grid_card = UI_DIR / "CloudMediaGridCard.swift"
    assert grid_card.is_file()
    grid_src = grid_card.read_text(encoding="utf-8")
    assert "struct CloudMediaGridCard" in grid_src
    assert "struct HomeQuickSourcesStrip" in grid_src


def test_quark_style_right_drawers_and_audio_presets():
    drawers = UI_DIR / "PlayerRightSideDrawers.swift"
    assert drawers.is_file()
    src = drawers.read_text(encoding="utf-8")
    assert "struct PlayerSpeedStripBar" in src
    assert "struct PlayerRightQuickSettingsDrawer" in src
    assert "struct PlayerRightQualityAudioDrawer" in src
    assert ".shadow(" not in src

    enhance = (ROOT / "Sources" / "Models" / "VideoEnhancementOptions.swift").read_text(encoding="utf-8")
    assert "case animation3D" in enhance
    assert "case sciFiCinema" in enhance
    assert "enum AudioEnhancementPreset" in enhance


def test_toggles_have_non_white_tint_in_dark_mode():
    # Prevent .tint(.white) cascade turning ON-state Toggles into white-on-white pills
    for path in sorted(UI_DIR.glob("*.swift")):
        lines = path.read_text(encoding="utf-8").splitlines()
        for idx, line in enumerate(lines):
            if "Toggle(" in line:
                window = "\n".join(lines[idx : idx + 6])
                assert ".tint(.white)" not in window, f"Toggle uses .tint(.white) in {path.name}:{idx + 1}"

    home_src = (UI_DIR / "InfuseHomeShellView.swift").read_text(encoding="utf-8")
    settings_block = home_src.split("private var settingsTab: some View", 1)[1]
    assert settings_block.count("Toggle(") == settings_block.count(".tint(.green)"), (
        "All settingsTab Toggles in InfuseHomeShellView must explicitly set .tint(.green)"
    )

    cloud_src = (UI_DIR / "CloudMediaLibraryView.swift").read_text(encoding="utf-8")
    for line in cloud_src.splitlines():
        if "Toggle(" in line:
            assert ".tint(.green)" in line, "CloudMediaLibraryView Toggle must explicitly set .tint(.green)"


def test_transport_buttons_and_top_pill_hit_and_layout_contracts():
    motion_src = (UI_DIR / "PlayerMotion.swift").read_text(encoding="utf-8")
    assert "interactive: Bool = false" in motion_src

    hud_src = (UI_DIR / "PlayerHUDComponents.swift").read_text(encoding="utf-8")
    center_block = hud_src.split("struct PlayerCenterTransportControls", 1)[1].split("struct PlayerSubtitleLayer", 1)[0]
    assert "GlassEffectContainer" not in center_block
    assert ".contentShape(Circle())" in center_block

    cards_src = (UI_DIR / "PlayerHUDOverlayCards.swift").read_text(encoding="utf-8")
    no_hud_block = cards_src.split("struct PlayerNoHUDCenterPlayButton", 1)[1]
    assert ".contentShape(Circle())" in no_hud_block
    notice_block = cards_src.split("if let notice = coordinator.streamNoticeText", 1)[1].split("if let toast =", 1)[0]
    assert ".allowsHitTesting(false)" in notice_block

    pill_src = (UI_DIR / "CinemaPlayerComponents.swift").read_text(encoding="utf-8")
    pill_block = pill_src.split("struct PlayerSystemStatusPill", 1)[1]
    assert ".fixedSize(horizontal: true, vertical: true)" in pill_block
    assert pill_block.count(".lineLimit(1)") >= 2


def test_ffmpeg_and_audio_engine_forbid_silent_error_swallowing():
    engine_dir = ROOT / "Sources" / "Engine"
    media_src = (engine_dir / "FFmpegDemuxDecodeSession+MediaDecode.swift").read_text(encoding="utf-8")
    assert "func reopenVideoCodec() -> Bool" in media_src
    assert "-> (emitted: Int, errorCode: Int32)" in media_src

    workers_src = (engine_dir / "FFmpegDemuxDecodeSession+Workers.swift").read_text(encoding="utf-8")
    assert "[ffmpeg][vdec][recover]" in workers_src
    assert "videoDecodingSuspended" in workers_src

    session_src = (engine_dir / "FFmpegDemuxDecodeSession.swift").read_text(encoding="utf-8")
    assert "recoverAndStartAudioEngine(initialError:" in session_src


def test_stage2_lifecycle_state_machine_and_audio_system_observers():
    engine_dir = ROOT / "Sources" / "Engine"
    sm_path = engine_dir / "FFmpegPlaybackStateMachine.swift"
    assert sm_path.is_file()
    sm_src = sm_path.read_text(encoding="utf-8")
    assert "enum FFmpegPlaybackLifecyclePhase" in sm_src
    assert "struct FFmpegPlaybackStateMachine" in sm_src

    rebuff_src = (engine_dir / "FFmpegDemuxDecodeSession+AudioRebuffer.swift").read_text(encoding="utf-8")
    assert "AVAudioEngineConfigurationChange" in rebuff_src
    assert "mediaServicesWereResetNotification" in rebuff_src


def test_stage3_coordinator_interaction_state_machine_and_modular_split():
    sm_path = UI_DIR / "PlayerInteractionStateMachine.swift"
    assert sm_path.is_file()
    sm_src = sm_path.read_text(encoding="utf-8")
    assert "enum PlayerInteractionEvent" in sm_src
    assert "struct PlayerInteractionStateMachine" in sm_src

    for ext_name in (
        "PlayerCoordinator+CloudAndVariants.swift",
        "PlayerCoordinator+WatchHistory.swift",
        "PlayerCoordinator+Diagnostics.swift",
    ):
        assert (UI_DIR / ext_name).is_file(), f"Missing {ext_name}"

    coord_lines = (UI_DIR / "PlayerCoordinator.swift").read_text(encoding="utf-8").splitlines()
    assert len(coord_lines) < 900, f"PlayerCoordinator.swift too large: {len(coord_lines)} lines"
    coord_src = "\n".join(coord_lines)
    assert "var interactionStateMachine = PlayerInteractionStateMachine()" in coord_src
    assert "func dispatchInteraction(" in coord_src


def test_glassmusic_fluid_metal_backdrop_msl_and_fallback_contracts():
    backdrop_path = ROOT / "GlassMusicSources" / "UI" / "FluidMetalBackdropView.swift"
    assert backdrop_path.is_file()
    src = backdrop_path.read_text(encoding="utf-8")

    msl_match = re.search(r'static let mslSource = """(.*?)"""', src, re.S)
    assert msl_match is not None, "FluidBackdropShader.mslSource not found"
    msl = msl_match.group(1)

    # MSL forbids non-static `constant` local arrays inside function bodies;
    # such declarations fail at runtime inside MTLDevice.makeLibrary(source:).
    func_match = re.search(r"float2 acousticLensWarp\([^\)]*\)\s*\{(.*?)\n    \}", msl, re.S)
    assert func_match is not None, "acousticLensWarp missing from MSL source"
    assert "constant float" not in func_match.group(1), (
        "constant arrays must be at program scope, not inside acousticLensWarp()"
    )
    assert "constant float2 kLensAnchors[6]" in msl

    # Never fall back to the old hardcoded dark purple gradient, and always log + keep blurred artwork fallback.
    assert "UIColor(red: 0.14, green: 0.10, blue: 0.22" not in src
    assert "AppLogger.shared.log(.player" in src
    assert "fallbackArtworkLayer" in src


def test_glassmusic_youtube_auto_match_original_artist_and_score_contracts():
    audio_src = (ROOT / "GlassMusicSources" / "Services" / "AudioService.swift").read_text(encoding="utf-8")
    # Never fabricate track.artist when YTM returns no artist run
    assert "fallbackArtist.isEmpty ? track.artist : fallbackArtist" not in audio_src
    # Must use unified rankYouTubeCandidates instead of blind YTM-first sort
    assert "static func rankYouTubeCandidates(" in audio_src
    assert "Self.rankYouTubeCandidates(scored, expectedArtists: expectedArtists)" in audio_src
    # Phase 1 & 2 must enforce requireArtistMatch: true
    assert "requireArtistMatch: true" in audio_src


def test_glassmusic_spotify_home_normalization_and_spotlight_contracts():
    spotify_src = (ROOT / "GlassMusicSources" / "Services" / "SpotifyService.swift").read_text(encoding="utf-8")
    home_src = (ROOT / "GlassMusicSources" / "UI" / "HomeView.swift").read_text(encoding="utf-8")

    # Data layer must normalize repeated same-title sections & excess loose singletons across all 4 entry paths
    assert "nonisolated static func normalize(_ sections: [SpotifyNativeHomeSection]) -> [SpotifyNativeHomeSection]" in spotify_src
    assert spotify_src.count("SpotifyNativeHomeSection.normalize(") >= 5, (
        "normalize() must be wired into cache init/asFeed and all 3 Pathfinder/WebView parsers"
    )

    # UI layer must render true 1-item sections as full-width official Spotlight cards, not lonely square cards
    assert "if section.items.count == 1, let singleItem = section.items.first" in home_src
    assert "private func spotifySpotlightSectionView(title: String, item: SpotifyNativeHomeItem)" in home_src


def test_glassmusic_p0_deadlock_download_and_autorecommend_contracts():
    gm = ROOT / "GlassMusicSources"

    # P0-1: ITunesRateLimiter must release transferred slot if cooldown triggers after resume
    pub_src = (gm / "Services" / "PublicMetadataService.swift").read_text(encoding="utf-8")
    assert "if !granted || Date() < cooldownUntil { return false }" not in pub_src
    assert "if Date() < cooldownUntil {\n                // Slot ownership was transferred" in pub_src

    # P0-5: DownloadManager must stream via URLSession.download off-main and validate HTTP 2xx
    dl_src = (gm / "Player" / "DownloadManager.swift").read_text(encoding="utf-8")
    assert "for try await byte in asyncBytes" not in dl_src
    assert "URLSession.shared.download(for:" in dl_src
    assert "(200..<300).contains(http.statusCode)" in dl_src
    assert "guard !downloadingIDs.contains(track.id)" in dl_src

    # P1: AutoRecommendEngine must read Spotify token from KeychainStore (not deleted UserDefaults key)
    rec_src = (gm / "Player" / "AutoRecommendEngine.swift").read_text(encoding="utf-8")
    assert 'UserDefaults.standard.string(forKey: "GlassMusic.spotify.accessToken")' not in rec_src
    assert 'KeychainStore.readOrMigrate(\n            keychainKey: "GlassMusic.spotify.accessToken"' in rec_src


def test_glassmusic_extension_sandbox_and_security_contracts():
    gm = ROOT / "GlassMusicSources"
    rt_src = (gm / "Services" / "GlassExtensionRuntime.swift").read_text(encoding="utf-8")

    # P0-2/P0-3/P0-4: Isolated ephemeral URLSession, SSRF private host guard, manifest hosts/permissions, no self retain in exceptionHandler
    assert "self.manifest.id)] JS 异常" not in rt_src
    assert "URLSessionConfiguration.ephemeral" in rt_src
    assert "Self.isBlockedPrivateHost(host)" in rt_src
    assert "self.manifest.hasPermission(\"net\")" in rt_src
    assert "self.manifest.isHostAllowed(host)" in rt_src
    assert 'rawName.contains("\\\\")' in rt_src

    # P1: Spotify PKCE state must not bypass when nil/empty; signOut cancels refresh task; WebDAV enforces HTTPS
    sp_src = (gm / "Services" / "SpotifyService.swift").read_text(encoding="utf-8")
    assert "guard let state, !state.isEmpty, state == expectedState else" in sp_src
    assert "activeTokenRefreshTask?.cancel()" in sp_src

    acc_src = (gm / "Services" / "AccountSyncService.swift").read_text(encoding="utf-8")
    assert 'scheme == "https"' in acc_src


def test_glassmusic_concurrency_and_swiftui_perf_contracts():
    gm = ROOT / "GlassMusicSources"

    # No blocking Thread.sleep or DispatchSemaphore inside LockScreenArtworkEngine
    lock_src = (gm / "Services" / "LockScreenArtworkEngine.swift").read_text(encoding="utf-8")
    assert "Thread.sleep(" not in lock_src
    assert "DispatchSemaphore" not in lock_src
    assert "await writer.finishWriting()" in lock_src

    # AudioSpectrumEngine uses OSAllocatedUnfairLock instead of UB &os_unfair_lock_s
    spec_src = (gm / "Player" / "AudioSpectrumEngine.swift").read_text(encoding="utf-8")
    assert "OSAllocatedUnfairLock" in spec_src
    assert "os_unfair_lock_s()" not in spec_src

    # YouTubeWebExtractor guards fallback tasks with loadGeneration + !Task.isCancelled and no components.url!
    yt_src = (gm / "Services" / "YouTubeWebExtractor.swift").read_text(encoding="utf-8")
    assert "components.url!" not in yt_src
    assert "self.loadGeneration == generation" in yt_src

    # No @StateObject wrapping .shared singletons anywhere in GlassMusicSources/UI
    for path in sorted((gm / "UI").glob("*.swift")):
        src = path.read_text(encoding="utf-8")
        assert not re.search(r"@StateObject\s+(?:private\s+)?var\s+\w+\s*=\s*\w+\.shared", src), (
            f"@StateObject wrapping .shared singleton in {path.name}"
        )

    # Lyrics Equatable checks content & timing; Metal backdrop observes willResignActive; FullPlayer pauses hidden TimelineView
    lyr_src = (gm / "UI" / "LyricsView.swift").read_text(encoding="utf-8")
    assert "lhs.line.text == rhs.line.text" in lyr_src
    assert "lhs.line.translation == rhs.line.translation" in lyr_src

    metal_src = (gm / "UI" / "FluidMetalBackdropView.swift").read_text(encoding="utf-8")
    assert "willResignActiveNotification" in metal_src

    fp_src = (gm / "UI" / "FullPlayerView.swift").read_text(encoding="utf-8")
    assert "TimelineView(.animation(minimumInterval: 0.25, paused: isPaused))" in fp_src


def test_glassmusic_ios26_appearance_no_purple_and_search_fallback_contracts():
    gm = ROOT / "GlassMusicSources"

    # 1. Default light-first monochrome theme + user-selectable accent color (never force dark globally)
    app_src = (gm / "GlassMusicApp.swift").read_text(encoding="utf-8")
    assert ".preferredColorScheme(.dark)" not in app_src
    assert ".preferredColorScheme(appearance.preferredColorScheme)" in app_src
    assert "Color.purple" not in app_src

    design_src = (gm / "UI" / "ProfileDesignSystem.swift").read_text(encoding="utf-8")
    assert "final class AppAppearanceStore" in design_src
    assert "enum AppAccentPreset" in design_src
    assert "struct AppearanceSettingsView" in design_src

    # 2. Artwork fallback never uses hardcoded purple gradient
    art_src = (gm / "Services" / "ArtworkService.swift").read_text(encoding="utf-8")
    assert "Color(red: 0.22, green: 0.14, blue: 0.30)" not in art_src
    assert "Color(.secondarySystemFill)" in art_src

    # 3. Search engine resilience: Spotify Pathfinder fallback + Apple Music multi-region fallback + Aggregated fallback
    sp_src = (gm / "Services" / "SpotifyService.swift").read_text(encoding="utf-8")
    assert "parseSearchTracksAsFullTracks" in sp_src
    assert "Pathfinder searchTracks fallback hit" in sp_src

    meta_src = (gm / "Services" / "PublicMetadataService.swift").read_text(encoding="utf-8")
    assert 'for fallbackCountry in ["hk", "us"]' in meta_src

    search_src = (gm / "UI" / "SearchView.swift").read_text(encoding="utf-8")
    assert "AggregatedSearchService.searchAll" in search_src

    # 4. Lyrics auto-hide + tap reveal + pause reveal
    lyr_src = (gm / "UI" / "LyricsView.swift").read_text(encoding="utf-8")
    assert ".onChange(of: player.isPlaying)" in lyr_src
    assert "if isTransportAutoHidden && !isImmersiveFullscreen" in lyr_src

    # 5. Playback resilience: ANDROID_VR pure-audio 403 cooldown + 5s YouTube watchdog + Spotify 401/429 short-circuit
    audio_src = (gm / "Services" / "AudioService.swift").read_text(encoding="utf-8")
    assert "static func recordPureAudioPlaybackFailure(" in audio_src
    player_src = (gm / "Player" / "AudioPlayerManager.swift").read_text(encoding="utf-8")
    assert "await AudioService.recordPureAudioPlaybackFailure(reason: reason)" in player_src
    assert "let watchdogSeconds: UInt64 = resolved.source == .youtube ? 5 : 8" in player_src
    assert "authRefreshCooldownUntil" in sp_src
    assert "lastHomeWebAPIExtrasAttemptAt" in sp_src

    # 6. Bilibili anti-remix filter + BlockedCandidateStore + AMLL NetEase upgrade + per-source lyrics offset
    bili_src = (gm / "Services" / "BilibiliAudioResolver.swift").read_text(encoding="utf-8")
    assert "enum BlockedCandidateStore" in bili_src
    assert "isRemixedOrAlteredMetadata(" in bili_src
    assert "BlockedCandidateStore.isBlocked(" in bili_src

    lyrics_svc_src = (gm / "Services" / "LyricsService.swift").read_text(encoding="utf-8")
    assert lyrics_svc_src.count("private static func fetchAMLLByNetEaseID(") == 1
    assert "func reportBadCandidateAndSwitch()" in player_src
    assert "lyricsOffsetStorageKey(for track: Track, candidateID: String?)" in player_src

    # 7. Progressive top edge fade, landscape player non-clipping, dark chrome & lyrics auto-rematch contracts
    fp_src = (gm / "UI" / "FullPlayerView.swift").read_text(encoding="utf-8")
    assert (gm / "UI" / "ProgressiveEdgeSystem.swift").is_file()
    assert not (gm / "UI" / "BrowseView.swift").exists(), "Dead BrowseView.swift should stay removed"
    assert ".preferredColorScheme(.dark)" in fp_src
    assert "landscapeLayoutMetrics(" in fp_src
    assert "selectBestAndEnrich(" in lyrics_svc_src
    assert "scheduleRealDurationLyricsAutoRematch(" in player_src
    assert "CompanionCoverParticipationLayer" in (gm / "UI" / "XiaomanCompanion.swift").read_text(encoding="utf-8")
    assert "glassReadProgressiveTopEdgeFade(" in (ROOT / "GlassReadSources" / "UI" / "GlassReadDesignSystem.swift").read_text(encoding="utf-8")
    assert (ROOT / "Sources" / "UI" / "GlassMPVProgressiveEdge.swift").is_file()


def test_glassmusic_light_mode_contrast_and_icon_vinyl_contracts():
    gm = ROOT / "GlassMusicSources"

    # 1. Permanent light/dark contrast guardrails (prevents white-on-white & black-on-black regressions)
    cd_src = (gm / "UI" / "CollectionDetailViews.swift").read_text(encoding="utf-8")
    assert "spotifyGreen = Color.white" not in cd_src
    assert "Color.black : Color.white" not in cd_src
    assert "Color.white : Color.black" not in cd_src
    assert ".foregroundStyle(.white.opacity(0.65))" not in cd_src
    assert ".immersive(dominantColor, isDark: true)" not in cd_src

    skel_src = (gm / "UI" / "HomeSkeletonView.swift").read_text(encoding="utf-8")
    assert "Color.white.opacity(" not in skel_src
    assert "Color.black : Color.white" not in skel_src
    assert "Color.contrastOnAccent : Color.primary" in skel_src

    home_src = (gm / "UI" / "HomeView.swift").read_text(encoding="utf-8")
    assert "ProgressView().tint(.white)" not in home_src

    yt_src = (gm / "UI" / "YouTubeNativeHomeView.swift").read_text(encoding="utf-8")
    assert ".tint(.white)" not in yt_src

    lib_src = (gm / "UI" / "LibraryView.swift").read_text(encoding="utf-8")
    assert "sel ? Color.black : Color.primary" not in lib_src

    app_src = (gm / "GlassMusicApp.swift").read_text(encoding="utf-8")
    assert "filter == category ? Color.black : Color.white" not in app_src

    # 2. Desktop App Icon accuracy: persisted fallback + foreground reconcile
    design_src = (gm / "UI" / "ProfileDesignSystem.swift").read_text(encoding="utf-8")
    assert "persistedOptionKey" in design_src
    assert "static func resolve(" in design_src
    assert "UIApplication.didBecomeActiveNotification" in design_src

    # 3. Xiaoman Vinyl Cover Participation: frameless audiophile vinyl, zero spindle dot over face
    xm_src = (gm / "UI" / "XiaomanCompanion.swift").read_text(encoding="utf-8")
    assert "fill(Color.black.opacity(0.55))" not in xm_src
    assert "AngularGradient(" in xm_src
    assert "originalCoverWithVinylReturnPill" in xm_src








