"""Deterministic Y-axis (model/thinking) & Z-axis (web-brain) router for GlassMPV / GlassMusic."""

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
LARGE_FILE_LINE_THRESHOLD = 1200

WEB_BRAIN_PROMPT_KEYWORDS = (
    "日志",
    "排查",
    "为什么慢",
    "很慢",
    "卡顿",
    "黑屏",
    "内存爬升",
    "死锁",
    "架构",
    "重构",
    "体检",
    "审计",
    "全量",
    "切源",
    "音源",
    "-19730",
    "sabr",
    "innertube",
)
WEB_BRAIN_OPS_KEYWORDS = (
    "查ci",
    "查 ci",
    "下ipa",
    "下 ipa",
    "改版本",
    "更新state",
    "更新 state",
    "发版",
)
HIGH_COMPLEXITY_MODULES = (
    "VTOpticalFlowEngine.swift",
    "RemoteStreamOpticalFlowWorker.swift",
    "SpotifyService.swift",
    "AudioService.swift",
    "AudioPlayerManager.swift",
    "ProxyUpstreamRelays.swift",
)


@dataclass(frozen=True)
class RouteRecommendation:
    model: str
    thinking: str
    orchestrator: bool
    reason: str
    long_chat_action: str
    matched_files: tuple[str, ...]
    web_brain: bool = False
    web_brain_model: str = ""
    web_brain_reason: str = ""
    web_brain_cmd: str = ""

    def format_line(self) -> str:
        orch = "开启 Orchestrator" if self.orchestrator else "关闭 Orchestrator"
        lines = [f"[MODEL-ROUTE] {self.model} ({self.thinking}) | {orch} | 依据: {self.reason}"]
        if self.web_brain:
            lines.append(
                f"[WEB-BRAIN] 建议分流网页外脑 ({self.web_brain_model}) | 依据: {self.web_brain_reason}"
            )
            if self.web_brain_cmd:
                lines.append(f"[WEB-BRAIN CMD] {self.web_brain_cmd}")
        else:
            lines.append("[WEB-BRAIN] 本地直出（无需打包喂外脑）")
        if self.long_chat_action != "正常":
            lines.append(f"[LONG-CHAT GATE] {self.long_chat_action}")
        return "\n".join(lines)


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
    if not (norm.startswith("Sources/UI/") or norm.startswith("GlassMusicSources/UI/")):
        return False
    if Path(norm).suffix.lower() != ".swift":
        return False
    # Coordinators and system bridges touch concurrency/AVFoundation/PiP state; route them to Neon.
    return "Coordinator" not in name and "Manager" not in name and "Bridge" not in name


def _count_file_lines(repo_root: Path | None, rel_path: str) -> int:
    if repo_root is None:
        return 0
    candidate = Path(rel_path)
    full_path = candidate if candidate.is_absolute() else repo_root / rel_path
    if not full_path.is_file():
        return 0
    try:
        with full_path.open("r", encoding="utf-8", errors="ignore") as f:
            return sum(1 for _ in f)
    except OSError:
        return 0


def _build_pack_cmd(code_files: list[str], *, with_log: bool) -> str:
    file_args = " ".join(f'-f "{f}"' for f in code_files[:4])
    log_flag = " --latest-log" if with_log else ""
    base = f'python scripts/pack_gemini_consult.py --topic "<任务焦点>" --desktop{log_flag}'
    return f"{base} {file_args}".strip()


def _decide_web_brain(
    code_files: list[str],
    *,
    task: str | None,
    failed_rounds: int,
    with_log: bool,
    prompt_text: str,
    repo_root: Path | None,
    large_file_threshold: int,
) -> tuple[bool, str, str, str]:
    if task == "ops":
        return False, "", "", ""

    lowered_prompt = prompt_text.strip().lower()
    if lowered_prompt and any(kw in lowered_prompt for kw in WEB_BRAIN_OPS_KEYWORDS) and not code_files:
        return False, "", "", ""

    if failed_rounds >= 2 or task == "hard":
        return (
            True,
            "4 Carbon (高思考)",
            "连续 ≥2 轮未解或底层疑难：交网页外脑深度会诊直出 code_patch，避免本地反复试错",
            _build_pack_cmd(code_files, with_log=with_log or True),
        )

    if with_log:
        return (
            True,
            "4 Neon (高思考)",
            "含实机日志联合排查：建议日志摘要 + 源码单包喂外脑定位根因",
            _build_pack_cmd(code_files, with_log=True),
        )

    if task == "refactor" or len(code_files) >= 3:
        return (
            True,
            "4 Neon (高思考)",
            f"跨文件迭代（{len(code_files)} 个代码文件）：先用外脑吃全量上下文出蓝图/补丁，本地轻审落盘",
            _build_pack_cmd(code_files, with_log=False),
        )

    large_hits: list[str] = []
    for f in code_files:
        lc = _count_file_lines(repo_root, f)
        if lc > large_file_threshold:
            large_hits.append(f"{Path(f).name}({lc}行)")
    if large_hits:
        return (
            True,
            "4 Neon (高思考)",
            f"命中超大核心文件 {', '.join(large_hits[:2])} (>{large_file_threshold}行)：外脑单包通读更省本地上下文",
            _build_pack_cmd(code_files, with_log=False),
        )

    if lowered_prompt:
        matched_kws = [kw for kw in WEB_BRAIN_PROMPT_KEYWORDS if kw in lowered_prompt]
        if matched_kws:
            return (
                True,
                "4 Neon (高思考)",
                f"首句命中高熵会诊信号（{'/'.join(matched_kws[:3])}）：建议先评估打包喂外脑",
                _build_pack_cmd(code_files, with_log="日志" in matched_kws),
            )

    if len(code_files) >= 2 and any(Path(f).name in HIGH_COMPLEXITY_MODULES for f in code_files):
        return (
            True,
            "4 Neon (高思考)",
            "涉及音视频/光流核心状态机多文件联动：适合外脑前置做 Swift 6 并发与竞态审校",
            _build_pack_cmd(code_files, with_log=False),
        )

    return False, "", "", ""


def recommend_route(
    files: list[str] | None = None,
    *,
    task: str | None = None,
    failed_rounds: int = 0,
    context_steps: int = 0,
    with_log: bool = False,
    prompt_text: str = "",
    repo_root: Path | None = None,
    large_file_threshold: int = LARGE_FILE_LINE_THRESHOLD,
) -> RouteRecommendation:
    normalized = tuple(_normalize_path(f) for f in (files or []) if f.strip())
    code_files = [f for f in normalized if not is_ops_only_file(f)]

    if failed_rounds >= 2 or context_steps >= 200:
        long_chat_action = (
            "已触发长对话/连续卡壳熔断：先用脚本浓缩日志与行号，收尾更新 STATE.md 后执行 /compact 或开新窗。"
        )
    else:
        long_chat_action = "正常"

    wb_use, wb_model, wb_reason, wb_cmd = _decide_web_brain(
        code_files,
        task=task,
        failed_rounds=failed_rounds,
        with_log=with_log,
        prompt_text=prompt_text,
        repo_root=repo_root,
        large_file_threshold=large_file_threshold,
    )

    if failed_rounds >= 2 or task == "hard":
        return RouteRecommendation(
            model="Neon (Extra) / Carbon (Medium)",
            thinking="Extra / Medium",
            orchestrator=False,
            reason="连续 2 轮未解或底层疑难：先脚本浓缩证据再单轮点射，定案即降档",
            long_chat_action=long_chat_action,
            matched_files=normalized,
            web_brain=wb_use,
            web_brain_model=wb_model,
            web_brain_reason=wb_reason,
            web_brain_cmd=wb_cmd,
        )

    if task == "ops" or (not code_files and task is None):
        return RouteRecommendation(
            model="Hydrogen",
            thinking="Low",
            orchestrator=False,
            reason="纯运维 / 文档 / 查 CI / 发版收尾或纯问答",
            long_chat_action=long_chat_action,
            matched_files=normalized,
            web_brain=wb_use,
            web_brain_model=wb_model,
            web_brain_reason=wb_reason,
            web_brain_cmd=wb_cmd,
        )

    if task == "refactor" or len(code_files) >= 4:
        return RouteRecommendation(
            model="Neon",
            thinking="Medium / High",
            orchestrator=True,
            reason="≥4 个文件跨模块迭代：开启 Orchestrator 先锁死签名与 #if 边界",
            long_chat_action=long_chat_action,
            matched_files=normalized,
            web_brain=wb_use,
            web_brain_model=wb_model,
            web_brain_reason=wb_reason,
            web_brain_cmd=wb_cmd,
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
            web_brain=wb_use,
            web_brain_model=wb_model,
            web_brain_reason=wb_reason,
            web_brain_cmd=wb_cmd,
        )

    return RouteRecommendation(
        model="Neon",
        thinking="Medium",
        orchestrator=False,
        reason="≤3 个文件的 Swift 6 / 并发 / CI 报错 / 测试修改直出",
        long_chat_action=long_chat_action,
        matched_files=normalized,
        web_brain=wb_use,
        web_brain_model=wb_model,
        web_brain_reason=wb_reason,
        web_brain_cmd=wb_cmd,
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
    parser = argparse.ArgumentParser(description="GlassMPV deterministic Y-axis & Z-axis (web-brain) router")
    parser.add_argument("--files", nargs="*", default=None, help="Target file paths (defaults to git status)")
    parser.add_argument(
        "--task",
        choices=("ops", "ui", "bug", "refactor", "hard"),
        default=None,
        help="Explicit task category override",
    )
    parser.add_argument("--failed-rounds", type=int, default=0, help="Consecutive unresolved rounds")
    parser.add_argument("--steps", type=int, default=0, help="Approximate conversation step count")
    parser.add_argument("--with-log", action="store_true", help="Task involves device log investigation")
    parser.add_argument("--prompt", default="", help="Optional user prompt text for Z-axis first-turn signal check")
    parser.add_argument(
        "--large-threshold",
        type=int,
        default=LARGE_FILE_LINE_THRESHOLD,
        help="Line threshold to flag large Swift files for web-brain offload",
    )
    parser.add_argument("--json", action="store_true", help="Output JSON")
    args = parser.parse_args(argv)

    repo_root = Path(__file__).resolve().parent.parent
    files = args.files if args.files is not None else detect_git_changed_files(repo_root)
    rec = recommend_route(
        files,
        task=args.task,
        failed_rounds=args.failed_rounds,
        context_steps=args.steps,
        with_log=args.with_log,
        prompt_text=args.prompt,
        repo_root=repo_root,
        large_file_threshold=args.large_threshold,
    )
    if args.json:
        print(json.dumps(asdict(rec), ensure_ascii=False, indent=2))
    else:
        print(rec.format_line())
    return 0


if __name__ == "__main__":
    sys.exit(main())
