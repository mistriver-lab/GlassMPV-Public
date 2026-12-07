"""Pack compact GlassMPV device log digests and Swift/Metal slices for Gemini.exe (4 Carbon) consultation."""

from __future__ import annotations

import argparse
from pathlib import Path
import re
import subprocess
import sys

try:
    import read_device_log
    import swift_outline
except ImportError:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import read_device_log
    import swift_outline


def _configure_utf8_stdio() -> None:
    if sys.platform == "win32":
        for stream in (sys.stdout, sys.stderr):
            try:
                if hasattr(stream, "reconfigure"):
                    stream.reconfigure(encoding="utf-8", errors="replace")
            except Exception:
                pass


_LINE_RANGE_RE = re.compile(r"^L?(\d+)-L?(\d+)$", re.IGNORECASE)


def parse_file_spec(spec: str) -> tuple[Path, str | None]:
    """Parse 'path[:symbol_or_Lstart-Lend]' while preserving Windows drive letters like 'C:\\...'."""
    if ":" not in spec:
        return Path(spec), None
    # Check if the only colon is a Windows drive letter (e.g. C:\foo.swift)
    if len(spec) >= 2 and spec[1] == ":" and spec[0].isalpha():
        rest_idx = spec.find(":", 2)
        if rest_idx == -1:
            return Path(spec), None
        return Path(spec[:rest_idx]), spec[rest_idx + 1 :].strip() or None
    path_part, selector = spec.rsplit(":", 1)
    return Path(path_part), selector.strip() or None


def _slice_lines(lines: list[str], start: int, end: int, max_lines: int = 80) -> str:
    s = max(1, start)
    e = min(len(lines), end, s + max_lines - 1)
    numbered = [f"{ln:4d}: {lines[ln - 1]}" for ln in range(s, e + 1)]
    if e < min(len(lines), end):
        numbered.append(f"... (truncated at {max_lines} lines; requested L{start}-L{end})")
    return "\n".join(numbered)


def build_file_context(path: Path, selector: str | None = None, max_snippet_lines: int = 75) -> str:
    """Build compact outline + targeted snippet for a Swift/Metal source file."""
    if not path.is_file():
        return f"### File: {path.as_posix()}\n[ERROR] File not found."

    text = path.read_text(encoding="utf-8", errors="replace")
    lines = text.splitlines()
    blocks: list[str] = [f"### File: {path.as_posix()} ({len(lines)} lines)"]

    if selector:
        m = _LINE_RANGE_RE.match(selector)
        if m:
            start, end = int(m.group(1)), int(m.group(2))
            blocks.append(f"Range L{start}-L{end}:")
            blocks.append(_slice_lines(lines, start, end, max_lines=max_snippet_lines))
            return "\n".join(blocks)

    if path.suffix.lower() == ".swift":
        items = swift_outline.extract_swift_outline(text)
        outline_text = swift_outline.format_outline(path, items, query=selector or "", limit=40)
        blocks.append(outline_text)
        if selector:
            matched = [
                it for it in items
                if it["kind"] != "MARK"
                and (selector.lower() in str(it["name"]).lower() or selector.lower() in str(it["kind"]).lower())
            ]
            if matched:
                top = matched[0]
                start = int(top["start"])
                end = int(top["end"])
                blocks.append(f"Matched Snippet ({top['name']} [L{start}-{end}]):")
                blocks.append(_slice_lines(lines, start, end, max_lines=max_snippet_lines))
    else:
        # Metal shaders or other config/source files
        if selector:
            hits = [idx + 1 for idx, ln in enumerate(lines) if selector.lower() in ln.lower()]
            if hits:
                anchor = hits[0]
                start = max(1, anchor - 5)
                end = min(len(lines), anchor + max_snippet_lines - 6)
                blocks.append(f"Matched '{selector}' around L{anchor}:")
                blocks.append(_slice_lines(lines, start, end, max_lines=max_snippet_lines))
            else:
                blocks.append(f"[INFO] Keyword '{selector}' not found; showing head:")
                blocks.append(_slice_lines(lines, 1, min(len(lines), 40), max_lines=40))
        else:
            blocks.append(_slice_lines(lines, 1, min(len(lines), 60), max_lines=60))

    return "\n".join(blocks)


def build_consult_prompt(
    topic: str,
    file_specs: list[str] | None = None,
    log_path: Path | None = None,
    use_latest_log: bool = False,
    max_chars: int = 12000,
) -> str:
    """Assemble a compact, constraint-aware consultation brief for Gemini.exe (4 Carbon + High)."""
    sections: list[str] = [
        "# GlassMPV (iOS 26.0+ / Swift 6.0) 外脑会诊请求",
        "",
        "## 1. 硬性工程约束（请严格遵守）",
        "- 架构：纯原生系统管线 (AVFoundation / VideoToolbox / CoreMedia / CoreVideo / Metal / SwiftUI) + 唯一受控 SPM `kingslay/FFmpegKit 9.0.2`（严禁引入 MPVUI 或其他第三方库）。",
        "- 并发与锁：Swift 6.0 严格并发；严禁 `@Sendable` 闭包直接捕获 `super`；严禁 `DispatchQueue.main.sync`；`VTOpticalFlowEngine.swift` 异步任务区严禁直接 `.lock()/.unlock()`。",
        "- SDK 隔离：仅真机提供的 VideoToolbox 光流/超分 API 必须使用 `#if !targetEnvironment(simulator)` 隔离，确保模拟器 `GlassMPVTests` 可编译。",
        "",
        f"## 2. 本次会诊议题\n{topic.strip()}",
    ]

    # Device log section
    resolved_log: Path | None = log_path
    if resolved_log is None and use_latest_log:
        found = read_device_log.find_device_logs(limit=1)
        if found:
            resolved_log = found[0]

    if resolved_log is not None:
        if resolved_log.is_file():
            raw_log = resolved_log.read_text(encoding="utf-8", errors="replace")
            digest = read_device_log.summarize_device_log(raw_log, source_name=resolved_log.name)
            sections.append(f"## 3. 实机日志摘要\n```text\n{digest}\n```")
        else:
            sections.append(f"## 3. 实机日志摘要\n[WARN] 指定日志文件不存在: {resolved_log}")
    elif use_latest_log:
        sections.append("## 3. 实机日志摘要\n[INFO] 未在默认目录发现 GlassMPV-Log-*.txt")

    # Source outline & snippets
    if file_specs:
        file_blocks: list[str] = ["## 4. 相关符号大纲与源码片段"]
        for spec in file_specs:
            p, sel = parse_file_spec(spec)
            file_blocks.append(build_file_context(p, sel))
        sections.append("\n\n".join(file_blocks))

    sections.append(
        "## 5. 期望输出格式\n"
        "1. 根因定位（结合日志指标与代码行号，不臆测未提供部分）。\n"
        "2. 最小可落地修复方案（给出关键函数签名与精确修改点，注明 `#if !targetEnvironment(simulator)` 与 Swift 6 并发边界）。\n"
        "3. 回归验证点（本地 `swift_preflight.py` / `GlassMPVTests` 关注项）。"
    )

    result = "\n\n".join(sections)
    if len(result) > max_chars:
        result = result[: max_chars - 60].rstrip() + "\n\n... [truncated to max_chars budget for Gemini.exe]"
    return result


def _copy_to_clipboard(text: str) -> bool:
    if sys.platform != "win32":
        return False
    try:
        subprocess.run(
            ["clip.exe"],
            input=text.encode("utf-16-le"),
            check=True,
        )
        return True
    except Exception:
        return False


def main(argv: list[str] | None = None) -> int:
    _configure_utf8_stdio()
    parser = argparse.ArgumentParser(
        description="Pack GlassMPV device log digest and Swift/Metal outlines for Gemini.exe consultation."
    )
    parser.add_argument("--topic", "-t", required=True, help="Concise technical issue or question")
    parser.add_argument(
        "--file",
        "-f",
        action="append",
        default=[],
        help="File spec: path[:symbol_keyword|Lstart-Lend] (repeatable)",
    )
    parser.add_argument("--log", type=Path, help="Explicit GlassMPV-Log-*.txt path")
    parser.add_argument("--latest-log", action="store_true", help="Auto-include latest device log digest")
    parser.add_argument("--max-chars", type=int, default=12000, help="Max prompt characters")
    parser.add_argument("--out", type=Path, help="Write packed prompt to file")
    parser.add_argument("--clip", action="store_true", help="Copy packed prompt to Windows clipboard")
    args = parser.parse_args(argv)

    prompt = build_consult_prompt(
        topic=args.topic,
        file_specs=args.file,
        log_path=args.log,
        use_latest_log=args.latest_log,
        max_chars=args.max_chars,
    )

    if args.out:
        args.out.parent.mkdir(parents=True, exist_ok=True)
        args.out.write_text(prompt, encoding="utf-8")
        print(f"[OK] Wrote consult brief ({len(prompt)} chars) -> {args.out}")

    if args.clip:
        if _copy_to_clipboard(prompt):
            print(f"[OK] Copied consult brief ({len(prompt)} chars) to Windows clipboard.")
        else:
            print("[WARN] Clipboard copy failed; printed to stdout instead.", file=sys.stderr)

    if not args.out:
        print(prompt)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
