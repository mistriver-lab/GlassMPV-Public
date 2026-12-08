"""Offline Swift 6 / Metal / iOS SDK static preflight checks for GlassMPV."""

from __future__ import annotations

import argparse
from pathlib import Path
import re
import sys


def _configure_utf8_stdio() -> None:
    if sys.platform == "win32":
        for stream in (sys.stdout, sys.stderr):
            try:
                if hasattr(stream, "reconfigure"):
                    stream.reconfigure(encoding="utf-8", errors="replace")
            except Exception:
                pass


SWIFT_FILE_LINE_RATCHET: dict[str, int] = {
    "Sources/Engine/VTOpticalFlowEngine.swift": 3790,
    "tests/OpticalFlowAlgorithmTests.swift": 2820,
    "Sources/Engine/MetalVideoEnhancer.swift": 1020,
    "Sources/Engine/MetalVideoEnhancer+OffscreenPasses.swift": 620,
    "Sources/Engine/MetalVideoEnhancer+Testing.swift": 540,
    "Sources/Engine/MetalVideoEnhancer+FlowWarp.swift": 420,
    "Sources/Engine/RemoteStreamOpticalFlowWorker.swift": 2020,
    "Sources/UI/PlayerCoordinator.swift": 900,
    "Sources/UI/LiquidGlassPlayerView.swift": 1610,
    "Sources/Engine/ProxyUpstreamRelays.swift": 1590,
    "Sources/Engine/MediaSourceClients.swift": 1510,
    "Sources/Engine/RealDeviceDiagnosticSuite.swift": 1440,
    "Sources/UI/CloudMediaLibraryView.swift": 1380,
    "tests/OpticalFlowSchedulingTests.swift": 1300,
    "tests/GlassMPVTests.swift": 1150,
    "Sources/Engine/OpticalFlowPlayerController+RemoteStream.swift": 1050,
    "Sources/Engine/LocalHTTPStreamProxy.swift": 1040,
    "tests/LocalHTTPStreamProxyTests.swift": 1000,
    "Sources/UI/PlayerLibraryAndSubtitleSheets.swift": 840,
    "Sources/Models/SubtitleModels.swift": 790,
    "Sources/Engine/OpticalFlowPlayerController+LocalDecode.swift": 770,
    "Sources/Engine/MetalPyramidOpticalFlow.swift": 730,
    "Sources/Engine/OpticalFlowPlanningAndBudget.swift": 680,
    "Sources/UI/InfuseHomeShellView.swift": 660,
}

REAL_DEVICE_ONLY_VT_SYMBOLS = (
    "VTFrameProcessor",
    "VTLowLatencyFrameInterpolationConfiguration",
    "VTLowLatencyFrameInterpolationParameters",
    "VTLowLatencySuperResolutionScalerConfiguration",
    "VTFrameRateConversionConfiguration",
    "VTFrameRateConversionParameters",
)

_REAL_DEVICE_VT_RE = re.compile(
    r"\b(" + "|".join(REAL_DEVICE_ONLY_VT_SYMBOLS) + r")\b"
)

_ASYNC_FUNC_HEADER_RE = re.compile(r"\bfunc\s+[A-Za-z_]\w*\s*(?:<[^>]*>)?\s*\(")
_SYNC_FUNC_HEADER_RE = re.compile(r"\bfunc\s+[A-Za-z_]\w*\s*(?:<[^>]*>)?\s*\(")
_SYNC_CLOSURE_RE = re.compile(
    r"\b(?:withCheckedContinuation|withUnsafeContinuation|"
    r"withCheckedThrowingContinuation|withUnsafeThrowingContinuation|"
    r"withLock)\s*(?:\([^)]*\))?\s*\{"
)
_DISPATCH_ASYNC_RE = re.compile(r"\bDispatchQueue\b[^\n{]*\.(?:async|sync)\s*(?:\([^)]*\))?\s*\{")
_TASK_OPEN_RE = re.compile(r"\bTask(?:\.detached)?\s*(?:\([^)]*\))?\s*\{")
_TASK_CANCEL_HANDLER_RE = re.compile(r"\bwithTaskCancellationHandler\s*\{")
_ON_CANCEL_RE = re.compile(r"\}\s*onCancel\s*:\s*\{")
_LOCK_CALL_RE = re.compile(r"\.(?:lock|unlock)\s*\(")
_METAL_KERNEL_RE = re.compile(
    r"\b(?:kernel|vertex|fragment)\s+[\w:<>\s]+?\s+(\w+)\s*\("
)


def strip_swift_comments_and_strings(source: str) -> str:
    """Strip Swift comments and string literals while preserving exact line numbers."""
    out: list[str] = []
    i = 0
    n = len(source)
    in_line_comment = False
    block_depth = 0
    string_mode: str | None = None  # "single" or "triple"
    interp_paren_depths: list[int] = []

    while i < n:
        ch = source[i]
        nxt = source[i + 1] if i + 1 < n else ""
        nxt3 = source[i : i + 3]

        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
                out.append("\n")
            i += 1
            continue

        if block_depth > 0:
            if ch == "/" and nxt == "*":
                block_depth += 1
                i += 2
            elif ch == "*" and nxt == "/":
                block_depth -= 1
                i += 2
            elif ch == "\n":
                out.append("\n")
                i += 1
            else:
                i += 1
            continue

        if string_mode is not None:
            if ch == "\\" and i + 1 < n:
                if nxt == "(":
                    string_mode_prev = string_mode
                    string_mode = None
                    interp_paren_depths.append((1, string_mode_prev))  # type: ignore[arg-type]
                    out.append("(")
                    i += 2
                    continue
                if nxt == "\n":
                    out.append("\n")
                i += 2
                continue
            if string_mode == "triple" and nxt3 == '"""':
                string_mode = None
                i += 3
                continue
            if string_mode == "single" and ch == '"':
                string_mode = None
                i += 1
                continue
            if ch == "\n":
                out.append("\n")
            i += 1
            continue

        if ch == "/" and nxt == "/":
            in_line_comment = True
            i += 2
        elif ch == "/" and nxt == "*":
            block_depth = 1
            i += 2
        elif nxt3 == '"""':
            string_mode = "triple"
            out.append('""')
            i += 3
        elif ch == '"':
            string_mode = "single"
            out.append('""')
            i += 1
        else:
            if interp_paren_depths:
                depth, prev_mode = interp_paren_depths[-1]  # type: ignore[misc]
                if ch == "(":
                    interp_paren_depths[-1] = (depth + 1, prev_mode)  # type: ignore[assignment]
                elif ch == ")":
                    depth -= 1
                    if depth == 0:
                        interp_paren_depths.pop()
                        string_mode = prev_mode
                    else:
                        interp_paren_depths[-1] = (depth, prev_mode)  # type: ignore[assignment]
            out.append(ch)
            i += 1

    return "".join(out)


def _strip_c_comments(source: str) -> str:
    """Strip C/Metal line and block comments while preserving line numbers."""
    out: list[str] = []
    i = 0
    n = len(source)
    in_line = False
    in_block = False
    while i < n:
        ch = source[i]
        nxt = source[i + 1] if i + 1 < n else ""
        if in_line:
            if ch == "\n":
                in_line = False
                out.append("\n")
            i += 1
            continue
        if in_block:
            if ch == "*" and nxt == "/":
                in_block = False
                i += 2
            elif ch == "\n":
                out.append("\n")
                i += 1
            else:
                i += 1
            continue
        if ch == "/" and nxt == "/":
            in_line = True
            i += 2
        elif ch == "/" and nxt == "*":
            in_block = True
            i += 2
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def check_balanced_preprocessor(path: Path, cleaned: str) -> list[str]:
    """Verify #if / #elseif / #else / #endif directives are balanced."""
    errors: list[str] = []
    depth = 0
    for lineno, raw in enumerate(cleaned.splitlines(), 1):
        s = raw.strip()
        if re.match(r"^#if\b", s):
            depth += 1
        elif re.match(r"^#(?:elseif|else)\b", s):
            if depth <= 0:
                errors.append(f"{path}:L{lineno}: unexpected {s.split()[0]} without matching #if")
                return errors
        elif re.match(r"^#endif\b", s):
            depth -= 1
            if depth < 0:
                errors.append(f"{path}:L{lineno}: unmatched #endif")
                return errors
    if depth != 0:
        errors.append(f"{path}: unclosed #if preprocessor directive(s) (depth={depth})")
    return errors


def check_simulator_sdk_isolation(path: Path, cleaned: str) -> list[str]:
    """Ensure iphoneos-only VideoToolbox optical flow APIs are guarded by #if !targetEnvironment(simulator)."""
    errors: list[str] = []
    # Stack entries: True = inside !simulator, False = inside simulator, None = neutral
    if_stack: list[bool | None] = []

    for lineno, raw in enumerate(cleaned.splitlines(), 1):
        s = raw.strip()
        if re.match(r"^#if\b", s):
            if "!targetEnvironment(simulator)" in s:
                if_stack.append(True)
            elif "targetEnvironment(simulator)" in s:
                if_stack.append(False)
            else:
                if_stack.append(None)
            continue
        if re.match(r"^#else\b", s):
            if if_stack:
                top = if_stack[-1]
                if top is False:
                    if_stack[-1] = True
                elif top is True:
                    if_stack[-1] = False
            continue
        if re.match(r"^#elseif\b", s):
            if if_stack:
                if "!targetEnvironment(simulator)" in s:
                    if_stack[-1] = True
                elif "targetEnvironment(simulator)" in s:
                    if_stack[-1] = False
                else:
                    if_stack[-1] = None
            continue
        if re.match(r"^#endif\b", s):
            if if_stack:
                if_stack.pop()
            continue

        m = _REAL_DEVICE_VT_RE.search(raw)
        if m and not any(entry is True for entry in if_stack):
            errors.append(
                f"{path}:L{lineno}: {m.group(1)} must be guarded by #if !targetEnvironment(simulator)"
            )

    return errors


def check_swift6_concurrency_hazards(path: Path, cleaned: str) -> list[str]:
    """Check for DispatchQueue.main.sync, mach_task_self_, and direct .lock()/.unlock() inside async scopes."""
    errors: list[str] = []
    lines = cleaned.splitlines()

    for lineno, raw in enumerate(lines, 1):
        if "DispatchQueue.main.sync" in raw:
            errors.append(f"{path}:L{lineno}: forbidden DispatchQueue.main.sync")
        if "mach_task_self_" in raw:
            errors.append(f"{path}:L{lineno}: forbidden mach_task_self_ (use task_self_trap())")

    # Brace-depth scope stack: list of (brace_depth, kind) where kind in {"async", "sync"}
    scope_stack: list[tuple[int, str]] = []
    brace_depth = 0
    pending_func_header: str | None = None
    pending_func_paren = 0

    for lineno, raw in enumerate(lines, 1):
        # Handle `onCancel: {` closing previous brace and opening sync closure
        if _ON_CANCEL_RE.search(raw):
            # Let character/line brace math update, then push sync if inside async
            pass

        # Track multi-line `func ... (` signatures up to opening `{`
        stripped = raw.strip()
        if pending_func_header is None and _ASYNC_FUNC_HEADER_RE.search(raw) and "{" not in raw:
            pending_func_header = raw
            pending_func_paren = raw.count("(") - raw.count(")")
        elif pending_func_header is not None:
            pending_func_header += " " + stripped
            pending_func_paren += raw.count("(") - raw.count(")")

        new_scope_kind: str | None = None
        if pending_func_header is not None and "{" in raw and pending_func_paren <= 0:
            header_before_brace = pending_func_header.split("{", 1)[0]
            new_scope_kind = "async" if re.search(r"\basync\b", header_before_brace) else "sync"
            pending_func_header = None
            pending_func_paren = 0
        elif pending_func_header is None and "{" in raw:
            before_brace = raw.split("{", 1)[0]
            if _SYNC_FUNC_HEADER_RE.search(before_brace):
                new_scope_kind = "async" if re.search(r"\basync\b", before_brace) else "sync"
            elif _SYNC_CLOSURE_RE.search(raw) or _DISPATCH_ASYNC_RE.search(raw) or _ON_CANCEL_RE.search(raw):
                new_scope_kind = "sync"
            elif _TASK_OPEN_RE.search(raw) or _TASK_CANCEL_HANDLER_RE.search(raw):
                new_scope_kind = "async"

        # Check lock/unlock against currently active scope BEFORE pushing/popping if same line has no '{'
        # or handle single-line scope check accurately
        open_braces = raw.count("{")
        close_braces = raw.count("}")

        if _LOCK_CALL_RE.search(raw):
            effective_kind = new_scope_kind if (new_scope_kind and open_braces > 0) else (
                scope_stack[-1][1] if scope_stack else "sync"
            )
            if effective_kind == "async":
                errors.append(
                    f"{path}:L{lineno}: direct .lock()/.unlock() inside async scope (move to sync helper)"
                )

        if close_braces > 0 and _ON_CANCEL_RE.search(raw):
            # `}` closes the withTaskCancellationHandler body, `{` opens sync onCancel
            brace_depth -= 1
            while scope_stack and brace_depth < scope_stack[-1][0]:
                scope_stack.pop()
            brace_depth += 1
            scope_stack.append((brace_depth, "sync"))
            # Handle any remaining braces on line beyond the "} onCancel: {" pair
            extra_open = max(0, open_braces - 1)
            extra_close = max(0, close_braces - 1)
            brace_depth += extra_open - extra_close
            while scope_stack and brace_depth < scope_stack[-1][0]:
                scope_stack.pop()
        else:
            if new_scope_kind is not None and open_braces > 0:
                target_depth = brace_depth + 1
                brace_depth += open_braces - close_braces
                if brace_depth >= target_depth:
                    scope_stack.append((target_depth, new_scope_kind))
            else:
                brace_depth += open_braces - close_braces

            while scope_stack and brace_depth < scope_stack[-1][0]:
                scope_stack.pop()

        if pending_func_header is not None and "{" in raw and pending_func_paren <= 0:
            pending_func_header = None
            pending_func_paren = 0

    return errors


def check_metal_shader_bindings(root: Path) -> list[str]:
    """Verify all makeFunction(name: \"...\") references in Sources/ match kernels in Sources/Metal/*.metal."""
    errors: list[str] = []
    metal_dir = root / "Sources" / "Metal"
    if not metal_dir.is_dir():
        return errors

    metal_funcs: set[str] = set()
    for mf in sorted(metal_dir.glob("*.metal")):
        cleaned_metal = _strip_c_comments(mf.read_text(encoding="utf-8", errors="replace"))
        for m in _METAL_KERNEL_RE.finditer(cleaned_metal):
            metal_funcs.add(m.group(1))

    sources_dir = root / "Sources"
    if not sources_dir.is_dir():
        return errors

    ref_re = re.compile(r'makeFunction\s*\(\s*name:\s*"([^"]+)"')
    for sf in sorted(sources_dir.rglob("*.swift")):
        src = sf.read_text(encoding="utf-8", errors="replace")
        for lineno, line in enumerate(src.splitlines(), 1):
            code = line.split("//", 1)[0]
            for m in ref_re.finditer(code):
                fn_name = m.group(1)
                if fn_name not in metal_funcs:
                    rel = sf.relative_to(root).as_posix()
                    errors.append(
                        f"{rel}:L{lineno}: Metal function '{fn_name}' not found in Sources/Metal/*.metal"
                    )
    return errors


def check_file_line_budgets(
    root: Path,
    ratchet: dict[str, int] | None = None,
    default_max: int = 650,
) -> list[str]:
    """Enforce file line-count ratchet on existing huge Swift files and cap new files at default_max."""
    errors: list[str] = []
    limits = SWIFT_FILE_LINE_RATCHET if ratchet is None else ratchet
    swift_files = sorted(
        list((root / "Sources").rglob("*.swift"))
        + list((root / "tests").glob("*.swift"))
    )
    for sf in swift_files:
        rel = sf.relative_to(root).as_posix()
        line_count = len(sf.read_text(encoding="utf-8", errors="replace").splitlines())
        budget = limits.get(rel, default_max)
        if line_count > budget:
            errors.append(
                f"{rel}: {line_count} lines exceeds budget {budget} (split into smaller module instead of inflating)"
            )
    return errors


_SENSITIVE_LEAK_PATTERNS: tuple[tuple[str, re.Pattern[str]], ...] = (
    ("local Windows user path", re.compile(r"[A-Za-z]:(?:[/\\]{1,2})Users(?:[/\\]{1,2})21920\b", re.IGNORECASE)),
    ("GitHub personal access token", re.compile(r"\b(?:ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\b")),
    ("Google/OpenAI API key", re.compile(r"\b(?:AIza[0-9A-Za-z_-]{20,}|sk-[A-Za-z0-9]{20,})\b")),
    ("private key block", re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----")),
)

_SENSITIVE_SCAN_EXEMPT: frozenset[str] = frozenset({
    "scripts/swift_preflight.py",
    "tests/test_workflow_gates.py",
})


def check_sensitive_leaks(root: Path) -> list[str]:
    """Scan tracked-style code/config files for accidental local paths, tokens, or private keys."""
    errors: list[str] = []
    candidates: list[Path] = []
    for sub in ("Sources", "tests", "scripts", ".github"):
        base = root / sub
        if base.is_dir():
            candidates.extend(sorted(p for p in base.rglob("*") if p.is_file()))
    for top in ("project.yml", "README.md", "CHANGELOG.md"):
        p = root / top
        if p.is_file():
            candidates.append(p)

    for path in candidates:
        rel = path.relative_to(root).as_posix()
        if rel in _SENSITIVE_SCAN_EXEMPT:
            continue
        if path.suffix.lower() in {".png", ".jpg", ".jpeg", ".xcassets", ".ipa", ".pyc", ".car"}:
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        for lineno, line in enumerate(text.splitlines(), 1):
            for label, pat in _SENSITIVE_LEAK_PATTERNS:
                if pat.search(line):
                    errors.append(f"{rel}:L{lineno}: potential {label} leak")
    return errors


def run_preflight(
    root: Path,
    ratchet: dict[str, int] | None = None,
    default_max: int = 650,
) -> list[str]:
    """Run all offline Swift 6 / Metal / ratchet preflight gates and return list of violations."""
    errors: list[str] = []
    sources_files = sorted((root / "Sources").rglob("*.swift")) if (root / "Sources").is_dir() else []
    test_files = sorted((root / "tests").glob("*.swift")) if (root / "tests").is_dir() else []

    for sf in sources_files + test_files:
        rel = Path(sf.relative_to(root).as_posix())
        raw = sf.read_text(encoding="utf-8", errors="replace")
        cleaned = strip_swift_comments_and_strings(raw)
        errors.extend(check_balanced_preprocessor(rel, cleaned))
        if sf in sources_files:
            errors.extend(check_simulator_sdk_isolation(rel, cleaned))
            errors.extend(check_swift6_concurrency_hazards(rel, cleaned))

    errors.extend(check_metal_shader_bindings(root))
    errors.extend(check_file_line_budgets(root, ratchet=ratchet, default_max=default_max))
    errors.extend(check_sensitive_leaks(root))
    return errors


def main(argv: list[str] | None = None) -> int:
    _configure_utf8_stdio()
    parser = argparse.ArgumentParser(description="Offline Swift 6 static preflight for GlassMPV.")
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parent.parent)
    args = parser.parse_args(argv)

    violations = run_preflight(args.root.resolve())
    if violations:
        print(f"[FAIL] Swift preflight found {len(violations)} issue(s):")
        for item in violations:
            print(f"  - {item}")
        return 1

    print("[PASS] Swift preflight: 0 issues (preprocessor, simulator isolation, Swift 6 locks, Metal bindings, line budgets).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
