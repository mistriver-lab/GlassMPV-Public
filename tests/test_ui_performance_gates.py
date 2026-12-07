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


