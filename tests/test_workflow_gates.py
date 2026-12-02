"""Unit tests for GlassMPV offline workflow gates and token-saving CLI helpers."""

from __future__ import annotations

from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS_DIR = ROOT / "scripts"
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import ci_watch  # noqa: E402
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
