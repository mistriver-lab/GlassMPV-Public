#!/usr/bin/env python3
"""Package GlassMusic standalone extensions into ZIP archives + index.json with SHA-256."""

from __future__ import annotations

import hashlib
import json
import pathlib
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
EXTENSIONS_DIR = ROOT / "Extensions"
DIST_DIR = EXTENSIONS_DIR / "dist"


def resolve_zh(val: object) -> str:
    if isinstance(val, str):
        return val
    if isinstance(val, dict):
        return str(val.get("zh-Hans") or val.get("zh") or val.get("en") or "")
    return ""


AUDIO_SORT_ORDER = [
    "glassmusic-audio-bilibili",
    "glassmusic-audio-kuwo",
    "glassmusic-audio-netease",
    "glassmusic-audio-youtube",
    "glassmusic-audio-meting",
    "glassmusic-aggregator",
    "glassmusic-audio-piped",
]

PLATFORM_SORT_ORDER = [
    "glassmusic-platform-netease",
    "glassmusic-platform-qqmusic",
    "glassmusic-platform-qishui",
    "glassmusic-platform-spotify",
    "glassmusic-platform-youtube",
    "glassmusic-platform-bilibili",
]

RECOMMENDED_AUDIO_IDS = {
    "glassmusic-audio-bilibili",
    "glassmusic-audio-kuwo",
}

EXPERIMENTAL_IDS = {
    "glassmusic-audio-piped",
}


def classify_extension(ext_id: str, manifest: dict) -> tuple[str, str, bool, bool]:
    all_reqs = {
        req
        for src in manifest.get("sources", [])
        for req in src.get("requires", [])
    }
    has_audio = "playback.audio@1" in all_reqs or "audio@1" in all_reqs
    has_catalog = bool(manifest.get("platform")) or any(
        cap in all_reqs
        for cap in ("auth@1", "coda.home@1", "home@1", "library@1", "search@1", "catalog@1")
    )
    recommended = ext_id in RECOMMENDED_AUDIO_IDS
    deprecated = ext_id in EXPERIMENTAL_IDS

    if has_audio and not has_catalog:
        category = "audio"
        if ext_id == "glassmusic-aggregator":
            tag = "轻量聚合兜底"
        elif deprecated:
            tag = "备用镜像（不稳定）"
        elif recommended:
            tag = "主力推荐音源"
        else:
            tag = "原生增强音源"
    elif has_catalog and not has_audio:
        category = "platform"
        tag = "平台登录与首页"
    else:
        category = "bundle"
        tag = "综合扩展"
    return category, tag, recommended, deprecated


def sort_key(entry: dict) -> tuple[int, int, str]:
    ext_id = entry["id"]
    category = entry.get("category", "bundle")
    if category == "audio":
        rank = AUDIO_SORT_ORDER.index(ext_id) if ext_id in AUDIO_SORT_ORDER else len(AUDIO_SORT_ORDER)
        return (0, rank, ext_id)
    if category == "platform":
        rank = PLATFORM_SORT_ORDER.index(ext_id) if ext_id in PLATFORM_SORT_ORDER else len(PLATFORM_SORT_ORDER)
        return (1, rank, ext_id)
    return (2, 0, ext_id)


def package_all() -> dict:
    DIST_DIR.mkdir(parents=True, exist_ok=True)
    entries = []

    for subdir in sorted(EXTENSIONS_DIR.iterdir()):
        if not subdir.is_dir() or subdir.name == "dist":
            continue
        manifest_path = subdir / "plugin.json"
        if not manifest_path.exists():
            continue
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        ext_id = manifest["id"]
        archive_path = DIST_DIR / f"{ext_id}.glassplugin"

        with zipfile.ZipFile(archive_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for file_path in sorted(subdir.rglob("*")):
                if file_path.is_file():
                    arcname = file_path.relative_to(subdir).as_posix()
                    zf.write(file_path, arcname)

        sha256 = hashlib.sha256(archive_path.read_bytes()).hexdigest()
        category, tag, recommended, deprecated = classify_extension(ext_id, manifest)
        entries.append(
            {
                "id": ext_id,
                "name": resolve_zh(manifest.get("name", ext_id)),
                "version": manifest.get("version", "1.0.0"),
                "description": resolve_zh(manifest.get("description", "")),
                "author": manifest.get("author", "GlassMusic"),
                "url": f"./{archive_path.name}",
                "sha256": sha256,
                "channel": "experimental" if deprecated else "stable",
                "category": category,
                "tag": tag,
                "recommended": recommended,
                "deprecated": deprecated,
            }
        )

    entries.sort(key=sort_key)

    index_payload = {
        "name": "GlassMusic 官方扩展源",
        "plugins": entries,
    }
    (DIST_DIR / "index.json").write_text(
        json.dumps(index_payload, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    return index_payload


if __name__ == "__main__":
    result = package_all()
    print(f"[OK] Packaged {len(result['plugins'])} extension(s) into {DIST_DIR}")
    for item in result["plugins"]:
        print(f"  - {item['id']} v{item['version']} sha256={item['sha256'][:12]}...")
