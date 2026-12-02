"""Zero-screenshot GlassMPV real-device log locator and compact digest summarizer."""

from __future__ import annotations

import argparse
from datetime import datetime
from pathlib import Path
import re
import statistics
import sys


def _configure_utf8_stdio() -> None:
    if sys.platform == "win32":
        for stream in (sys.stdout, sys.stderr):
            try:
                if hasattr(stream, "reconfigure"):
                    stream.reconfigure(encoding="utf-8", errors="replace")
            except Exception:
                pass


DEFAULT_SEARCH_DIRS = (
    Path.home() / "Documents" / "xwechat_files",
    Path(__file__).resolve().parent.parent / "dist",
)

_HEADER_KEYS = (
    "GlassMPV ",
    "Generated:",
    "Device:",
    "Engine:",
    "State:",
    "Resolution:",
    "FPS:",
    "Decoder:",
    "4K Super-Res Gated:",
    "Interpolation Verdict:",
    "HDR/EDR:",
    "ANE Target:",
    "Quality Enhance:",
    "ANE Counters:",
    "Snapshot Source:",
)

_FPS_RE = re.compile(r"fps=([0-9.]+|--)[^0-9.-]*->([0-9.]+|--)")
_COUNTER_RE = re.compile(r"\b(drop|fail|skip|interp)=([0-9]+)\b")
_BACKEND_RE = re.compile(r"backend=([^\s]+)")
_ANOMALY_RE = re.compile(
    r"(?:\bdrop=[1-9]\d*|\bfail=[1-9]\d*|\bfailed=[1-9]\d*|"
    r"\berror\b|\bfallback\b|\bstall\b|\btimeout\b|降级|异常|超时)",
    re.IGNORECASE,
)


def find_device_logs(search_dirs: tuple[Path, ...] | list[Path] | None = None, limit: int = 10) -> list[Path]:
    """Locate GlassMPV-Log-*.txt files sorted newest-first."""
    dirs = list(DEFAULT_SEARCH_DIRS) if search_dirs is None else list(search_dirs)
    found: list[tuple[float, Path]] = []
    seen: set[Path] = set()
    for base in dirs:
        if not base.is_dir():
            continue
        for p in base.rglob("GlassMPV-Log-*.txt"):
            try:
                rp = p.resolve()
                if rp not in seen and rp.is_file():
                    seen.add(rp)
                    found.append((rp.stat().st_mtime, rp))
            except OSError:
                continue
    found.sort(key=lambda item: item[0], reverse=True)
    return [p for _, p in found[:limit]]


def summarize_device_log(text: str, source_name: str = "") -> str:
    """Summarize a GlassMPV real-device diagnostic log into <= 80 compact lines."""
    lines = text.splitlines()
    out: list[str] = []
    if source_name:
        out.append(f"=== Device Log Digest: {source_name} ({len(lines)} lines) ===")
    else:
        out.append(f"=== Device Log Digest ({len(lines)} lines) ===")

    # Partition sections
    sections: dict[str, list[str]] = {"header": []}
    current_sec = "header"
    for raw in lines:
        s = raw.strip()
        if not s:
            continue
        if s.startswith("--- Runtime Telemetry Timeline"):
            current_sec = "timeline"
            sections.setdefault(current_sec, [])
            continue
        if s.startswith("--- UI Switch Audit"):
            current_sec = "ui_audit"
            sections.setdefault(current_sec, [])
            continue
        if s.startswith("--- Self Check"):
            current_sec = "self_check"
            sections.setdefault(current_sec, [])
            continue
        if s.startswith("--- Proxy & Pipeline Diagnostics"):
            current_sec = "proxy_diag"
            sections.setdefault(current_sec, [])
            continue
        if s.startswith("--- Optical Flow Logs"):
            current_sec = "flow_logs"
            sections.setdefault(current_sec, [])
            continue
        if s.startswith("--- Interpolation Telemetry"):
            current_sec = "header"
            continue
        sections.setdefault(current_sec, []).append(s)

    # 1. Core Header & Telemetry Snapshot
    for line in sections.get("header", []):
        if any(line.startswith(k) for k in _HEADER_KEYS) or len(out) < 12:
            out.append(f"  {line[:180]}")

    # 2. Timeline Aggregates
    tl = sections.get("timeline", [])
    if tl:
        out_fps_vals: list[float] = []
        in_fps_vals: list[float] = []
        max_drop = 0
        max_fail = 0
        max_skip = 0
        backends: list[str] = []
        anomalies: list[str] = []

        for row in tl:
            m_fps = _FPS_RE.search(row)
            if m_fps:
                if m_fps.group(1) != "--":
                    try:
                        in_fps_vals.append(float(m_fps.group(1)))
                    except ValueError:
                        pass
                if m_fps.group(2) != "--":
                    try:
                        out_fps_vals.append(float(m_fps.group(2)))
                    except ValueError:
                        pass
            for k, v in _COUNTER_RE.findall(row):
                val = int(v)
                if k == "drop":
                    max_drop = max(max_drop, val)
                elif k == "fail":
                    max_fail = max(max_fail, val)
                elif k == "skip":
                    max_skip = max(max_skip, val)
            mb = _BACKEND_RE.search(row)
            if mb:
                b = mb.group(1)
                if not backends or backends[-1] != b:
                    backends.append(b)
            if _ANOMALY_RE.search(row) and len(anomalies) < 5:
                anomalies.append(row[:160])

        fps_summary = "n/a"
        if out_fps_vals:
            fps_summary = (
                f"out_fps[min={min(out_fps_vals):.1f}, med={statistics.median(out_fps_vals):.1f}, max={max(out_fps_vals):.1f}]"
            )
        in_summary = f"in_fps~{statistics.median(in_fps_vals):.2f}" if in_fps_vals else ""
        out.append(
            f"--- Timeline Summary ({len(tl)} samples) ---"
        )
        out.append(
            f"  {in_summary} {fps_summary} | peak_drop={max_drop} | peak_fail={max_fail} | peak_skip={max_skip}"
        )
        if backends:
            out.append(f"  Backends: {' -> '.join(backends[:8])}")
        for row in tl[:2]:
            out.append(f"  [first] {row[:165]}")
        for row in tl[-3:]:
            if row not in tl[:2]:
                out.append(f"  [last]  {row[:165]}")
        for row in anomalies:
            out.append(f"  [warn]  {row}")

    # 3. UI Switch Audit
    ui = sections.get("ui_audit", [])
    if ui:
        out.append(f"--- UI Switch Audit ({len(ui)}) ---")
        for row in ui[:8]:
            out.append(f"  {row[:165]}")

    # 4. Self Check & Proxy Diagnostics
    sc = sections.get("self_check", [])
    if sc:
        out.append(f"--- Self Check ({len(sc)}) ---")
        for row in sc[:8]:
            out.append(f"  {row[:165]}")

    pd = sections.get("proxy_diag", [])
    if pd:
        out.append(f"--- Proxy Diagnostics ({len(pd)}) ---")
        for row in pd[:6]:
            out.append(f"  {row[:165]}")

    # 5. Optical Flow Logs (dedup warnings + tail)
    fl = sections.get("flow_logs", [])
    if fl:
        out.append(f"--- Optical Flow Logs ({len(fl)} lines, key + tail) ---")
        seen_msg: set[str] = set()
        key_lines: list[str] = []
        for row in fl:
            if _ANOMALY_RE.search(row) or "fallback" in row.lower() or "mode" in row.lower():
                norm = re.sub(r"^\[[^\]]+\]\s*", "", row)[:120]
                if norm not in seen_msg:
                    seen_msg.add(norm)
                    key_lines.append(row[:165])
                    if len(key_lines) >= 8:
                        break
        for row in key_lines:
            out.append(f"  [key]  {row}")
        for row in fl[-6:]:
            srow = row[:165]
            if srow not in [k for k in key_lines]:
                out.append(f"  [tail] {srow}")

    # Enforce hard 80-line cap
    if len(out) > 80:
        out = out[:79] + [f"  ... (truncated to 80 lines from {len(lines)} raw lines)"]
    return "\n".join(out)


def main(argv: list[str] | None = None) -> int:
    _configure_utf8_stdio()
    parser = argparse.ArgumentParser(description="Read & summarize latest GlassMPV real-device log without screenshots.")
    parser.add_argument("--file", type=Path, help="Explicit log file path")
    parser.add_argument("--dir", action="append", type=Path, default=[], help="Extra search directory")
    parser.add_argument("--list", action="store_true", help="List latest discovered log files")
    args = parser.parse_args(argv)

    if args.file:
        if not args.file.is_file():
            print(f"[ERROR] Log file not found: {args.file}", file=sys.stderr)
            return 1
        txt = args.file.read_text(encoding="utf-8", errors="replace")
        print(summarize_device_log(txt, source_name=str(args.file)))
        return 0

    search_dirs = list(args.dir) + list(DEFAULT_SEARCH_DIRS)
    logs = find_device_logs(search_dirs=search_dirs, limit=10)
    if not logs:
        print("[INFO] No GlassMPV-Log-*.txt found in search directories.")
        return 1

    if args.list:
        print(f"Found {len(logs)} recent GlassMPV device log(s):")
        for p in logs:
            st = p.stat()
            ts = datetime.fromtimestamp(st.st_mtime).strftime("%Y-%m-%d %H:%M:%S")
            print(f"  {ts} | {st.st_size / 1024:6.1f} KB | {p}")
        return 0

    latest = logs[0]
    txt = latest.read_text(encoding="utf-8", errors="replace")
    print(summarize_device_log(txt, source_name=str(latest)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
