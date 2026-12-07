"""Deterministic model & thinking-level router and long-conversation gate for GlassMPV."""

from __future__ import annotations

import argparse
from dataclasses import asdict, dataclass
import json
from pathlib import Path
import subprocess
import sys

OPS_FILENAMES = {"STATE.md", "CHANGELOG.md", "VERSION", "README.md", "GEMINI.md"}
OPS_EXTENSIONS = {".md", ".txt", ".yml", ".yaml", ".json"}
CODE_EXTENSIONS = {".swift", ".metal", ".py", ".sh", ".m", ".h"}


@dataclass(frozen=True)
class RouteRecommendation:
    model: str
    thinking: str
    orchestrator: bool
    reason: str
    long_chat_action: str
    matched_files: tuple[str, ...]

    def format_line(self) -> str:
        orch = "开启 Orchestrator" if self.orchestrator else "关闭 Orchestrator"
        line = f"[MODEL-ROUTE] {self.model} ({self.thinking}) | {orch} | 依据: {self.reason}"
        if self.long_chat_action != "正常":
            line += f"\n[LONG-CHAT GATE] {self.long_chat_action}"
        return line


def _normalize_path(path_str: str) -> str:
    return path_str.replace("\\", "/").lstrip("./")


def is_ops_only_file(path_str: str) -> bool:
    norm = _normalize_path(path_str)
    name = Path(norm).name
    suffix = Path(norm).suffix.lower()
    if name in OPS_FILENAMES:
        return True
    if norm.startswith(".agents/") or norm.startswith(".githooks/") or norm.startswith("docs/"):
        return suffix not in CODE_EXTENSIONS
    return suffix in OPS_EXTENSIONS and suffix not in CODE_EXTENSIONS


def is_pure_ui_file(path_str: str) -> bool:
    norm = _normalize_path(path_str)
    name = Path(norm).name
    if not norm.startswith("Sources/UI/"):
        return False
    if Path(norm).suffix.lower() != ".swift":
        return False
    # Coordinators and system bridges touch concurrency/AVFoundation/PiP state; route them to Neon.
    return "Coordinator" not in name and "Manager" not in name and "Bridge" not in name


def recommend_route(
    files: list[str] | None = None,
    *,
    task: str | None = None,
    failed_rounds: int = 0,
    context_steps: int = 0,
) -> RouteRecommendation:
    normalized = tuple(_normalize_path(f) for f in (files or []) if f.strip())
    code_files = [f for f in normalized if not is_ops_only_file(f)]

    if failed_rounds >= 2 or context_steps >= 200:
        long_chat_action = (
            "已触发长对话/连续卡壳熔断：先用脚本浓缩日志与行号，收尾更新 STATE.md 后执行 /compact 或开新窗。"
        )
    else:
        long_chat_action = "正常"

    if failed_rounds >= 2 or task == "hard":
        return RouteRecommendation(
            model="Neon (Extra) / Carbon (Medium)",
            thinking="Extra / Medium",
            orchestrator=False,
            reason="连续 2 轮未解或底层疑难：先脚本浓缩证据再单轮点射，定案即降档",
            long_chat_action=long_chat_action,
            matched_files=normalized,
        )

    if task == "ops" or (not code_files and task is None):
        return RouteRecommendation(
            model="Hydrogen",
            thinking="Low",
            orchestrator=False,
            reason="纯运维 / 文档 / 查 CI / 发版收尾或纯问答",
            long_chat_action=long_chat_action,
            matched_files=normalized,
        )

    if task == "refactor" or len(code_files) >= 4:
        return RouteRecommendation(
            model="Neon",
            thinking="Medium / High",
            orchestrator=True,
            reason="≥4 个文件跨模块迭代：开启 Orchestrator 先锁死签名与 #if 边界",
            long_chat_action=long_chat_action,
            matched_files=normalized,
        )

    if task == "ui" or (
        code_files and len(code_files) <= 2 and all(is_pure_ui_file(f) for f in code_files)
    ):
        return RouteRecommendation(
            model="Hydrogen",
            thinking="Medium",
            orchestrator=False,
            reason="≤2 个纯 SwiftUI 视图文件微调（不碰并发与音视频管线）",
            long_chat_action=long_chat_action,
            matched_files=normalized,
        )

    return RouteRecommendation(
        model="Neon",
        thinking="Medium",
        orchestrator=False,
        reason="≤3 个文件的 Swift 6 / 并发 / CI 报错 / 测试修改直出",
        long_chat_action=long_chat_action,
        matched_files=normalized,
    )


def detect_git_changed_files(repo_root: Path) -> list[str]:
    proc = subprocess.run(
        ["git", "status", "--porcelain"],
        cwd=repo_root,
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        return []
    files: list[str] = []
    for line in proc.stdout.splitlines():
        if len(line) >= 4:
            path_part = line[3:].strip()
            if " -> " in path_part:
                path_part = path_part.split(" -> ", 1)[1].strip()
            if path_part:
                files.append(path_part)
    return files


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="GlassMPV deterministic model & long-chat router")
    parser.add_argument("--files", nargs="*", default=None, help="Target file paths (defaults to git status)")
    parser.add_argument(
        "--task",
        choices=("ops", "ui", "bug", "refactor", "hard"),
        default=None,
        help="Explicit task category override",
    )
    parser.add_argument("--failed-rounds", type=int, default=0, help="Consecutive unresolved rounds")
    parser.add_argument("--steps", type=int, default=0, help="Approximate conversation step count")
    parser.add_argument("--json", action="store_true", help="Output JSON")
    args = parser.parse_args(argv)

    repo_root = Path(__file__).resolve().parent.parent
    files = args.files if args.files is not None else detect_git_changed_files(repo_root)
    rec = recommend_route(
        files,
        task=args.task,
        failed_rounds=args.failed_rounds,
        context_steps=args.steps,
    )
    if args.json:
        print(json.dumps(asdict(rec), ensure_ascii=False, indent=2))
    else:
        print(rec.format_line())
    return 0


if __name__ == "__main__":
    sys.exit(main())
