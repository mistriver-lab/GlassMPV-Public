"""Compact Swift symbol & MARK outline extractor with exact line ranges."""

from __future__ import annotations

import argparse
from pathlib import Path
import re
import sys

try:
    from swift_preflight import strip_swift_comments_and_strings
except ImportError:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    from swift_preflight import strip_swift_comments_and_strings


def _configure_utf8_stdio() -> None:
    if sys.platform == "win32":
        for stream in (sys.stdout, sys.stderr):
            try:
                if hasattr(stream, "reconfigure"):
                    stream.reconfigure(encoding="utf-8", errors="replace")
            except Exception:
                pass


_MARK_RE = re.compile(r"//\s*MARK:\s*-?\s*(.+)")
_DECL_RE = re.compile(
    r"^(?:(?:public|internal|private|fileprivate|open|final|nonisolated|@MainActor|@objc|static|class|override|mutating|convenience|required)\s+)*"
    r"(class|struct|enum|actor|protocol|extension|func|init|deinit)\b(.*)$"
)


def extract_swift_outline(source: str) -> list[dict[str, object]]:
    """Return MARK headings and type/function declarations with Lstart-Lend line ranges."""
    raw_lines = source.splitlines()
    cleaned_lines = strip_swift_comments_and_strings(source).splitlines()
    items: list[dict[str, object]] = []
    # Stack of (brace_depth_at_open, item_index)
    open_stack: list[tuple[int, int]] = []
    brace_depth = 0
    pending_header: tuple[int, str, str, int] | None = None  # (start_line, kind, title, paren_bal)

    for lineno in range(1, len(cleaned_lines) + 1):
        raw = raw_lines[lineno - 1]
        clean = cleaned_lines[lineno - 1]

        mark_match = _MARK_RE.search(raw)
        if mark_match:
            items.append(
                {
                    "kind": "MARK",
                    "name": mark_match.group(1).strip(),
                    "start": lineno,
                    "end": lineno,
                    "indent": 0,
                }
            )

        stripped = clean.strip()
        if pending_header is None:
            m = _DECL_RE.match(stripped)
            if m:
                kind = m.group(1)
                rest = m.group(2).strip()
                sig = f"{kind} {rest}".split("{", 1)[0].strip()
                sig = re.sub(r"\s+", " ", sig)[:90]
                if "{" in clean:
                    idx = len(items)
                    items.append(
                        {
                            "kind": kind,
                            "name": sig,
                            "start": lineno,
                            "end": lineno,
                            "indent": len(open_stack),
                        }
                    )
                    target_depth = brace_depth + 1
                    brace_depth += clean.count("{") - clean.count("}")
                    if brace_depth >= target_depth:
                        open_stack.append((target_depth, idx))
                    while open_stack and brace_depth < open_stack[-1][0]:
                        _, closed_idx = open_stack.pop()
                        items[closed_idx]["end"] = lineno
                    continue
                elif kind in ("func", "init", "deinit") or not stripped.endswith(";"):
                    # Might be multi-line signature or protocol requirement
                    pbal = clean.count("(") - clean.count(")")
                    pending_header = (lineno, kind, sig, pbal)
        else:
            start_ln, kind, sig, pbal = pending_header
            pbal += clean.count("(") - clean.count(")")
            if "{" in clean and pbal <= 0:
                idx = len(items)
                items.append(
                    {
                        "kind": kind,
                        "name": sig,
                        "start": start_ln,
                        "end": lineno,
                        "indent": len(open_stack),
                    }
                )
                pending_header = None
                target_depth = brace_depth + 1
                brace_depth += clean.count("{") - clean.count("}")
                if brace_depth >= target_depth:
                    open_stack.append((target_depth, idx))
                while open_stack and brace_depth < open_stack[-1][0]:
                    _, closed_idx = open_stack.pop()
                    items[closed_idx]["end"] = lineno
                continue
            elif stripped == "" or re.match(r"^(?:func|class|struct|enum|actor|protocol|extension|var|let)\b", stripped):
                # Protocol declaration without body
                pending_header = None
            else:
                pending_header = (start_ln, kind, sig, pbal)

        brace_depth += clean.count("{") - clean.count("}")
        while open_stack and brace_depth < open_stack[-1][0]:
            _, closed_idx = open_stack.pop()
            items[closed_idx]["end"] = lineno

    last_line = len(raw_lines)
    while open_stack:
        _, closed_idx = open_stack.pop()
        items[closed_idx]["end"] = last_line

    return items


def format_outline(path: Path, items: list[dict[str, object]], query: str = "", limit: int = 120) -> str:
    """Format outline entries into a compact line-numbered index."""
    filtered = [
        it for it in items
        if not query or query.lower() in str(it["name"]).lower() or query.lower() in str(it["kind"]).lower()
    ]
    lines = [f"Outline: {path.as_posix()} ({len(filtered)}/{len(items)} symbols)"]
    for it in filtered[:limit]:
        indent = "  " * int(it["indent"])
        start = int(it["start"])
        end = int(it["end"])
        span = f"L{start}" if start == end else f"L{start}-{end}"
        if it["kind"] == "MARK":
            lines.append(f"  [{span}] MARK: {it['name']}")
        else:
            lines.append(f"  {indent}[{span}] {it['name']}")
    if len(filtered) > limit:
        lines.append(f"  ... ({len(filtered) - limit} more; pass --filter <keyword> to narrow)")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    _configure_utf8_stdio()
    parser = argparse.ArgumentParser(description="Extract Swift symbol outline with line ranges.")
    parser.add_argument("file", type=Path, help="Path to .swift file")
    parser.add_argument("--filter", default="", help="Case-insensitive symbol substring filter")
    parser.add_argument("--limit", type=int, default=120, help="Max symbols to print")
    args = parser.parse_args(argv)

    target = args.file
    if not target.is_file():
        print(f"[ERROR] File not found: {target}", file=sys.stderr)
        return 1

    text = target.read_text(encoding="utf-8", errors="replace")
    items = extract_swift_outline(text)
    print(format_outline(target, items, query=args.filter, limit=args.limit))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
