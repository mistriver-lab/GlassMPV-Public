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
        if has_audio and not has_catalog:
            tag = "自研免登录音源"
        elif has_catalog and not has_audio:
            tag = "平台登录与首页"
        else:
            tag = "综合扩展"
        entries.append(
            {
                "id": ext_id,
                "name": resolve_zh(manifest.get("name", ext_id)),
                "version": manifest.get("version", "1.0.0"),
                "description": resolve_zh(manifest.get("description", "")),
                "author": manifest.get("author", "GlassMusic"),
                "url": f"./{archive_path.name}",
                "sha256": sha256,
                "channel": "stable",
                "tag": tag,
            }
        )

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
