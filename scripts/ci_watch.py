"""Single-shot GitHub Actions CI monitor, artifact downloader, and compact failure digest."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import subprocess
import sys


def _configure_utf8_stdio() -> None:
    if sys.platform == "win32":
        for stream in (sys.stdout, sys.stderr):
            try:
                if hasattr(stream, "reconfigure"):
                    stream.reconfigure(encoding="utf-8", errors="replace")
            except Exception:
                pass


_GH_PREFIX_RE = re.compile(r"^.*?\t.*?\t\d{4}-\d{2}-\d{2}T[\d:.]+Z\s*")
_ERROR_LINE_RE = re.compile(
    r"(?:: error:|fatal error:|Test Case .* failed|XCTAssert|BUILD FAILED|"
    r"Command CompileSwift failed|AssertionError|\bFAILED\b|error: )"
)


def extract_ci_failure_digest(raw_log: str, max_chars: int = 2500) -> str:
    """Extract deduplicated, bounded compiler/test failure lines from GitHub Actions logs."""
    raw_lines = raw_log.splitlines()
    cleaned_lines = [_GH_PREFIX_RE.sub("", line).rstrip() for line in raw_lines]

    snippets: list[str] = []
    seen: set[str] = set()
    for idx, line in enumerate(cleaned_lines):
        if not line or line.startswith("##["):
            continue
        if _ERROR_LINE_RE.search(line):
            start = max(0, idx - 1)
            end = min(len(cleaned_lines), idx + 2)
            for j in range(start, end):
                candidate = cleaned_lines[j].strip()
                if not candidate or candidate.startswith("##["):
                    continue
                norm = candidate[:180]
                if norm not in seen:
                    seen.add(norm)
                    snippets.append(norm)

    if not snippets:
        tail = [l.strip()[:180] for l in cleaned_lines[-20:] if l.strip()]
        snippets = tail or ["(no error lines extracted from CI log)"]

    out_lines: list[str] = []
    total = 0
    for item in snippets:
        addition = len(item) + 1
        if total + addition > max_chars:
            out_lines.append("... [truncated]")
            break
        out_lines.append(item)
        total += addition
    return "\n".join(out_lines)


def _run_gh(args: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["gh", *args],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )


def _get_latest_run(run_id: str | None = None) -> dict[str, object] | None:
    if run_id:
        res = _run_gh(["run", "view", run_id, "--json", "databaseId,status,conclusion,displayTitle,createdAt,headBranch,url"])
        if res.returncode == 0 and res.stdout.strip():
            return json.loads(res.stdout)
        return None
    res = _run_gh(["run", "list", "-L", "1", "--json", "databaseId,status,conclusion,displayTitle,createdAt,headBranch,url"])
    if res.returncode == 0 and res.stdout.strip():
        items = json.loads(res.stdout)
        return items[0] if items else None
    return None


def _print_failure_digest(run_id: str) -> None:
    log_res = _run_gh(["run", "view", run_id, "--log-failed"])
    raw = log_res.stdout or log_res.stderr or ""
    print("--- CI Failure Digest ---")
    print(extract_ci_failure_digest(raw))


def main(argv: list[str] | None = None) -> int:
    _configure_utf8_stdio()
    parser = argparse.ArgumentParser(description="Single-shot GitHub Actions CI monitor & IPA downloader.")
    parser.add_argument("--run-id", default="", help="Specific workflow run ID (defaults to latest)")
    parser.add_argument("--watch", action="store_true", help="Wait for run completion in one blocking call, then download IPA on success")
    parser.add_argument("--summary", action="store_true", help="Show compact status and failure digest of latest/specified run")
    parser.add_argument("--download-dir", type=Path, default=Path("dist"), help="Directory to download GlassMPV-unsigned-ipa")
    args = parser.parse_args(argv)

    run = _get_latest_run(args.run_id or None)
    if not run:
        print("[ERROR] Unable to query GitHub Actions runs via gh CLI.", file=sys.stderr)
        return 1

    rid = str(run["databaseId"])
    status = str(run.get("status", ""))
    conclusion = str(run.get("conclusion", "") or "")
    title = str(run.get("displayTitle", ""))
    print(f"CI Run {rid} | status={status} | conclusion={conclusion or 'pending'} | {title}")

    if args.watch and status != "completed":
        watch_res = subprocess.run(["gh", "run", "watch", rid, "--exit-status"])
        run = _get_latest_run(rid) or run
        status = str(run.get("status", ""))
        conclusion = str(run.get("conclusion", "") or "")
        print(f"CI Run {rid} finished | status={status} | conclusion={conclusion}")
        if watch_res.returncode != 0 or conclusion != "success":
            _print_failure_digest(rid)
            return 1

    if conclusion == "failure":
        _print_failure_digest(rid)
        return 1

    if args.watch and conclusion == "success":
        args.download_dir.mkdir(parents=True, exist_ok=True)
        dl_res = _run_gh(["run", "download", rid, "-n", "GlassMPV-unsigned-ipa", "-D", str(args.download_dir)])
        if dl_res.returncode != 0:
            print(f"[ERROR] Failed to download IPA artifact: {dl_res.stderr.strip()}", file=sys.stderr)
            return 1
        ipas = sorted(args.download_dir.glob("GlassMPV-*-unsigned.ipa"), key=lambda p: p.stat().st_mtime, reverse=True)
        for ipa in ipas[:3]:
            print(f"[IPA] {ipa.resolve()} ({ipa.stat().st_size / (1024 * 1024):.2f} MB)")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
