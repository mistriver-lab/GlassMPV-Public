"""Unit tests for GlassMPV offline workflow gates and token-saving CLI helpers."""

from __future__ import annotations

from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = ROOT / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import ci_watch  # noqa: E402
import model_router  # noqa: E402
import pack_gemini_consult  # noqa: E402
import read_device_log  # noqa: E402
import swift_outline  # noqa: E402
import swift_preflight  # noqa: E402


def test_swift_preflight_passes_current_repo():
    assert swift_preflight.run_preflight(ROOT) == []


def test_swift_preflight_catches_async_lock_but_allows_continuation():
    bad = """
    final class BadWorker {
        let lock = NSLock()
        func runAsync() async {
            lock.lock()
            lock.unlock()
        }
    }
    """
    cleaned_bad = swift_preflight.strip_swift_comments_and_strings(bad)
    errs_bad = swift_preflight.check_swift6_concurrency_hazards(Path("Bad.swift"), cleaned_bad)
    assert len(errs_bad) == 2

    good = """
    final class GoodWorker {
        let lock = NSLock()
        func runAsync() async {
            await withCheckedContinuation { cont in
                lock.lock()
                lock.unlock()
                cont.resume()
            }
        }
    }
    """
    cleaned_good = swift_preflight.strip_swift_comments_and_strings(good)
    assert swift_preflight.check_swift6_concurrency_hazards(Path("Good.swift"), cleaned_good) == []


def test_swift_preflight_catches_unguarded_vt_symbol_but_allows_strings_and_guarded():
    unguarded = """
    func setup() {
        let _ = VTLowLatencySuperResolutionScalerConfiguration.self
    }
    """
    cleaned_bad = swift_preflight.strip_swift_comments_and_strings(unguarded)
    errs = swift_preflight.check_simulator_sdk_isolation(Path("Unguarded.swift"), cleaned_bad)
    assert len(errs) == 1

    string_only_and_guarded = """
    let doc = "Uses VTLowLatencySuperResolutionScalerConfiguration on device"
    #if !targetEnvironment(simulator)
    func setupDevice() {
        let _ = VTLowLatencySuperResolutionScalerConfiguration.self
    }
    #endif
    """
    cleaned_ok = swift_preflight.strip_swift_comments_and_strings(string_only_and_guarded)
    assert swift_preflight.check_simulator_sdk_isolation(Path("Guarded.swift"), cleaned_ok) == []


def test_swift_preflight_catches_missing_metal_function(tmp_path: Path):
    (tmp_path / "Sources" / "Metal").mkdir(parents=True)
    (tmp_path / "Sources" / "Engine").mkdir(parents=True)
    (tmp_path / "tests").mkdir(parents=True)

    (tmp_path / "Sources" / "Metal" / "Demo.metal").write_text(
        "kernel void realKernel(uint tid [[thread_position_in_grid]]) {}\n",
        encoding="utf-8",
    )
    (tmp_path / "Sources" / "Engine" / "Demo.swift").write_text(
        'let fn1 = lib.makeFunction(name: "realKernel")\n'
        'let fn2 = lib.makeFunction(name: "typoKernel")\n',
        encoding="utf-8",
    )
    errs = swift_preflight.check_metal_shader_bindings(tmp_path)
    assert len(errs) == 1
    assert "typoKernel" in errs[0]


def test_swift_preflight_catches_unbalanced_preprocessor_and_line_budget(tmp_path: Path):
    bad_if = "#if DEBUG\nfunc x() {}\n"
    cleaned = swift_preflight.strip_swift_comments_and_strings(bad_if)
    assert len(swift_preflight.check_balanced_preprocessor(Path("If.swift"), cleaned)) == 1

    (tmp_path / "Sources").mkdir()
    (tmp_path / "tests").mkdir()
    (tmp_path / "Sources" / "TooBig.swift").write_text(
        "\n".join(["let x = 1"] * 700),
        encoding="utf-8",
    )
    budget_errs = swift_preflight.check_file_line_budgets(tmp_path, ratchet={}, default_max=650)
    assert len(budget_errs) == 1
    assert "700 lines exceeds budget 650" in budget_errs[0]


def test_swift_preflight_catches_sensitive_leaks(tmp_path: Path):
    (tmp_path / "Sources").mkdir()
    (tmp_path / "Sources" / "Leak.swift").write_text(
        'let home = "C:\\\\Users\\\\21920\\\\Desktop\\\\secret"\n'
        'let tok = "ghp_1234567890abcdef1234567890abcdef"\n',
        encoding="utf-8",
    )
    errs = swift_preflight.check_sensitive_leaks(tmp_path)
    assert len(errs) == 2
    assert any("local Windows user path" in e for e in errs)
    assert any("GitHub personal access token" in e for e in errs)


def test_swift_outline_on_real_model_file():
    opts = ROOT / "Sources" / "Models" / "OpticalFlowOptions.swift"
    items = swift_outline.extract_swift_outline(opts.read_text(encoding="utf-8"))
    names = [str(it["name"]) for it in items]
    assert any("enum InterpolationMode" in n for n in names)
    assert any("enum OpticalFlowTargetFPS" in n for n in names)
    formatted = swift_outline.format_outline(opts, items, query="InterpolationMode")
    assert "InterpolationMode" in formatted
    assert "[L" in formatted


def test_read_device_log_summary_compact_and_complete():
    sample_log = "\n".join(
        [
            "GlassMPV v0.1.0-beta.33 (Build 104)",
            "Generated: 2026-12-02T08:56:03Z",
            "Device: iPhone16,2 | Version 27.0.1",
            "Resolution: 3840x2160",
            "FPS: 23.98 -> 48.6 fps",
            "--- Interpolation Telemetry ---",
            "Interpolation Verdict: ANE光流生效 | 已生成 6968 帧",
            "ANE Counters: interpolated=6968 | skipped=0 | failed=0 | actualFPS=48.6",
            "--- Runtime Telemetry Timeline (120) ---",
        ]
        + [
            f"[16:53:{i:02d}.000] [ANE] 播放中 t={i}.0s 3840x2160 fps=24.0->48.6 target=2x backend=ANE_LowLatency q=5 drop=0 ane(interp={i*10},skip=0,fail=0)"
            for i in range(60)
        ]
        + [
            "[16:54:00.000] [ANE] 播放中 t=60.0s 3840x2160 fps=24.0->24.0 target=2x backend=ANE_LowLatency q=0 drop=3 ane(interp=600,skip=2,fail=1)",
            "--- UI Switch Audit (1) ---",
            "[16:53:40] user set target=60fps",
            "--- Optical Flow Logs (4) ---",
            "[16:53:41] info normal start",
            "[16:54:00] warning fallback triggered due to stall",
        ]
    )
    digest = read_device_log.summarize_device_log(sample_log, source_name="sample.txt")
    lines = digest.splitlines()
    assert len(lines) <= 80
    assert "v0.1.0-beta.33" in digest
    assert "peak_drop=3" in digest
    assert "peak_fail=1" in digest
    assert "fallback triggered" in digest


def test_ci_watch_failure_digest_truncation_and_dedup():
    raw_lines = [
        "build-ios\tRun XCTest\t2026-12-02T08:25:10Z /Users/runner/Foo.swift:12:5: error: cannot find 'bar' in scope",
        "build-ios\tRun XCTest\t2026-12-02T08:25:10Z /Users/runner/Foo.swift:12:5: error: cannot find 'bar' in scope",
    ] + [
        f"build-ios\tRun XCTest\t2026-12-02T08:25:{i%60:02d}Z /Users/runner/File{i}.swift:1:1: error: failure number {i} with extra diagnostic payload padding text"
        for i in range(60)
    ]
    digest = ci_watch.extract_ci_failure_digest("\n".join(raw_lines), max_chars=900)
    assert len(digest) <= 950
    assert digest.count("cannot find 'bar' in scope") == 1
    assert "[truncated]" in digest


def test_model_router_deterministic_tiers_and_long_chat_gate():
    ops_rec = model_router.recommend_route(["STATE.md", "CHANGELOG.md"])
    assert ops_rec.model == "Hydrogen"
    assert ops_rec.thinking == "Low"
    assert ops_rec.orchestrator is False

    ui_rec = model_router.recommend_route(["Sources/UI/TopCapsuleHUDView.swift"])
    assert ui_rec.model == "Hydrogen"
    assert ui_rec.thinking == "Medium"
    assert ui_rec.orchestrator is False

    # Coordinators in Sources/UI/ touch concurrency/PiP state and must escalate to Neon (Medium).
    coord_rec = model_router.recommend_route(["Sources/UI/PlayerCoordinator+PictureInPicture.swift"])
    assert coord_rec.model == "Neon"
    assert coord_rec.thinking == "Medium"
    assert coord_rec.orchestrator is False

    refactor_rec = model_router.recommend_route(
        [
            "Sources/Engine/PictureInPictureCoordinator.swift",
            "Sources/Models/UserPreferencesStore.swift",
            "Sources/UI/PlayerCoordinator+PictureInPicture.swift",
            "tests/RemoteStreamSuperResAndFallbackTests.swift",
        ]
    )
    assert refactor_rec.model == "Neon"
    assert refactor_rec.orchestrator is True

    hard_rec = model_router.recommend_route(
        ["Sources/Engine/VTOpticalFlowEngine.swift"],
        failed_rounds=2,
        context_steps=210,
    )
    assert "Neon (Extra)" in hard_rec.model
    assert "STATE.md" in hard_rec.long_chat_action


def _read_project_rules_text() -> str:
    parts = [(ROOT / ".agents" / "rules" / "GEMINI.md").read_text(encoding="utf-8")]
    ops_guide = ROOT / "docs" / "OPERATIONS_GUIDE.md"
    if ops_guide.is_file():
        parts.append(ops_guide.read_text(encoding="utf-8"))
    return "\n".join(parts)


def test_gemini_rule_contains_codified_model_router_gate():
    gemini_rule = _read_project_rules_text()
    assert "scripts/model_router.py" in gemini_rule
    assert "Hydrogen (Low)" in gemini_rule
    assert "Hydrogen (Medium)" in gemini_rule
    assert "Neon (Medium)" in gemini_rule


def test_pack_gemini_consult_combines_log_and_swift_outline(tmp_path: Path):
    p, sel = pack_gemini_consult.parse_file_spec(r"C:\repo\Sources\Foo.swift:spatial")
    assert str(p).endswith("Foo.swift")
    assert sel == "spatial"

    p2, sel2 = pack_gemini_consult.parse_file_spec("Sources/Foo.swift:L10-L25")
    assert p2 == Path("Sources/Foo.swift")
    assert sel2 == "L10-L25"

    log_file = tmp_path / "GlassMPV-Log-test.txt"
    log_file.write_text(
        "\n".join(
            [
                "GlassMPV v0.1.0-beta.47 (Build 133)",
                "Resolution: 3840x2160",
                "FPS: 23.98 -> 47.95 fps",
                "Interpolation Verdict: ANE光流生效 | 已生成 120 帧",
            ]
        ),
        encoding="utf-8",
    )

    opts_path = ROOT / "Sources" / "Models" / "OpticalFlowOptions.swift"
    brief = pack_gemini_consult.build_consult_prompt(
        topic="spatial2x -19730 熔断排查",
        file_specs=[f"{opts_path}:InterpolationMode"],
        log_path=log_file,
        max_chars=6000,
    )
    assert "spatial2x -19730 熔断排查" in brief
    assert "v0.1.0-beta.47" in brief
    assert "InterpolationMode" in brief
    assert "#if !targetEnvironment(simulator)" in brief
    assert "handoff_to_agy_bus" in brief
    assert "Gemini.exe" not in brief
    assert len(brief) <= 6000


def test_model_router_z_axis_web_brain_triggers_and_guards(tmp_path: Path):
    # 1. Pure ops / docs must NEVER trigger web-brain
    ops_rec = model_router.recommend_route(["STATE.md", "CHANGELOG.md"], prompt_text="查CI并更新STATE")
    assert ops_rec.web_brain is False
    assert "本地直出" in ops_rec.format_line()

    # 2. Small GlassMusicSources/UI view stays Hydrogen (Medium) + local
    small_ui = tmp_path / "GlassMusicSources" / "UI" / "SmallSheet.swift"
    small_ui.parent.mkdir(parents=True)
    small_ui.write_text("\n".join(["struct SmallSheet {}"] * 80), encoding="utf-8")
    ui_rec = model_router.recommend_route(
        ["GlassMusicSources/UI/SmallSheet.swift"],
        repo_root=tmp_path,
    )
    assert ui_rec.model == "Hydrogen"
    assert ui_rec.thinking == "Medium"
    assert ui_rec.web_brain is False

    # 3. Real large Swift file (>1200 lines) triggers web-brain offload
    big_file = tmp_path / "GlassMusicSources" / "Services" / "HugeService.swift"
    big_file.parent.mkdir(parents=True)
    big_file.write_text("\n".join(["let line = 1"] * 1350), encoding="utf-8")
    big_rec = model_router.recommend_route(
        ["GlassMusicSources/Services/HugeService.swift"],
        repo_root=tmp_path,
    )
    assert big_rec.web_brain is True
    assert "4 Neon" in big_rec.web_brain_model
    assert "1350行" in big_rec.web_brain_reason
    assert "--desktop" in big_rec.web_brain_cmd

    # 4. >=3 code files triggers web-brain
    multi_rec = model_router.recommend_route(
        [
            "GlassMusicSources/Services/A.swift",
            "GlassMusicSources/Services/B.swift",
            "GlassMusicSources/UI/C.swift",
        ]
    )
    assert multi_rec.web_brain is True
    assert "3 个代码文件" in multi_rec.web_brain_reason

    # 5. Device log investigation triggers web-brain with --latest-log
    log_rec = model_router.recommend_route(
        ["GlassMusicSources/Services/AudioService.swift"],
        with_log=True,
    )
    assert log_rec.web_brain is True
    assert "--latest-log" in log_rec.web_brain_cmd

    # 6. First-turn high-entropy prompt signal triggers web-brain even before listing files
    prompt_rec = model_router.recommend_route(
        [],
        prompt_text="这是日志目前链接速度慢一点，切换音源不知道播放哪一条",
    )
    assert prompt_rec.web_brain is True
    assert "日志" in prompt_rec.web_brain_reason

    # 7. Hard / 2+ failed rounds escalates web-brain to 4 Carbon
    hard_rec = model_router.recommend_route(
        ["Sources/Engine/VTOpticalFlowEngine.swift"],
        failed_rounds=2,
    )
    assert hard_rec.web_brain is True
    assert "4 Carbon" in hard_rec.web_brain_model


def test_pack_gemini_consult_desktop_drop_replaces_old_pack_and_sanitizes(tmp_path: Path):
    from datetime import datetime

    drop_dir = tmp_path / "外脑投递箱"
    drop_dir.mkdir()
    old_pack = drop_dir / "[0900]《ipa开发》_旧包.md"
    other_app_pack = drop_dir / "[0905]《其他工程》_保留.md"
    old_pack.write_text("old", encoding="utf-8")
    other_app_pack.write_text("keep", encoding="utf-8")

    written = pack_gemini_consult.write_desktop_drop_package(
        "# brief",
        '切源/慢:日志?*"排查"',
        desktop_dir=tmp_path,
        app_name="ipa开发",
        now=datetime(2026, 12, 21, 10, 15),
    )
    assert written.is_file()
    assert written.name.startswith("[1015]《ipa开发》_")
    assert not old_pack.exists()
    assert other_app_pack.exists()
    assert written.read_text(encoding="utf-8") == "# brief"


def test_gemini_rule_contains_web_brain_z_axis_gate():
    gemini_rule = _read_project_rules_text()
    assert "Z 轴外脑分流门禁" in gemini_rule
    assert "pack_gemini_consult.py" in gemini_rule
    assert "桌面/外脑投递箱" in gemini_rule
    assert "GlassMusicSources/UI/" in gemini_rule


def test_ci_watch_native_git_helpers_and_no_plugin_rule():
    assert ci_watch.parse_github_repo_slug("https://github.com/mistriver-lab/GlassMPV-Public.git") == "mistriver-lab/GlassMPV-Public"
    assert ci_watch.parse_github_repo_slug("git@github.com:mistriver-lab/GlassMPV.git") == "mistriver-lab/GlassMPV"
    gemini_rule = _read_project_rules_text()
    assert "git credential fill" in gemini_rule
    assert "严禁调用 Antigravity `github` 插件" in gemini_rule
