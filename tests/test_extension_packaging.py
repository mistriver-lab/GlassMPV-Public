import hashlib
import json
import pathlib
import subprocess
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent


def test_build_extensions_packages_zero_login_aggregator():
    proc = subprocess.run(
        [sys.executable, str(ROOT / "scripts" / "build_extensions.py")],
        cwd=str(ROOT),
        capture_output=True,
        text=True,
        check=True,
    )
    assert "[OK] Packaged" in proc.stdout

    dist_dir = ROOT / "Extensions" / "dist"
    index_path = dist_dir / "index.json"
    archive_path = dist_dir / "glassmusic-aggregator.glassplugin"
    assert index_path.exists()
    assert archive_path.exists()

    index = json.loads(index_path.read_text(encoding="utf-8"))
    assert index["name"] == "GlassMusic 官方扩展源"
    entries = {item["id"]: item for item in index["plugins"]}
    assert "glassmusic-aggregator" in entries

    agg = entries["glassmusic-aggregator"]
    actual_sha = hashlib.sha256(archive_path.read_bytes()).hexdigest()
    assert agg["sha256"] == actual_sha

    with zipfile.ZipFile(archive_path, "r") as zf:
        names = set(zf.namelist())
        assert "plugin.json" in names
        assert "index.js" in names
        manifest = json.loads(zf.read("plugin.json").decode("utf-8"))
        # Must be a standalone zero-login audio source (no auth@1 required)
        all_reqs = {
            req
            for src in manifest.get("sources", [])
            for req in src.get("requires", [])
        }
        assert "playback.audio@1" in all_reqs
        assert "auth@1" not in all_reqs

    # Verify all 6 official platform extensions are packaged with valid SHA-256 and platform metadata
    expected_platforms = {
        "glassmusic-platform-netease": "netease",
        "glassmusic-platform-qqmusic": "qq_music",
        "glassmusic-platform-qishui": "qishui",
        "glassmusic-platform-spotify": "spotify",
        "glassmusic-platform-youtube": "youtube",
        "glassmusic-platform-bilibili": "bilibili",
    }
    for ext_id, expected_platform in expected_platforms.items():
        assert ext_id in entries, f"Missing platform extension {ext_id}"
        entry = entries[ext_id]
        assert entry["tag"] == "平台登录与首页"
        pkg_path = dist_dir / f"{ext_id}.glassplugin"
        assert pkg_path.exists()
        assert entry["sha256"] == hashlib.sha256(pkg_path.read_bytes()).hexdigest()
        with zipfile.ZipFile(pkg_path, "r") as zf:
            manifest = json.loads(zf.read("plugin.json").decode("utf-8"))
            assert manifest.get("platform") == expected_platform
            reqs = {
                req
                for src in manifest.get("sources", [])
                for req in src.get("requires", [])
            }
            assert "auth@1" in reqs
            assert "playback.audio@1" not in reqs

    # Verify all 6 native-backed standalone audio extensions are packaged with valid SHA-256
    expected_native_audio = [
        "glassmusic-audio-bilibili",
        "glassmusic-audio-kuwo",
        "glassmusic-audio-youtube",
        "glassmusic-audio-netease",
        "glassmusic-audio-meting",
        "glassmusic-audio-piped",
    ]
    for ext_id in expected_native_audio:
        assert ext_id in entries, f"Missing native audio extension {ext_id}"
        entry = entries[ext_id]
        assert entry["category"] == "audio"
        assert entry["tag"] in {"主力推荐音源", "原生增强音源", "备用镜像（不稳定）"}
        pkg_path = dist_dir / f"{ext_id}.glassplugin"
        assert pkg_path.exists()
        assert entry["sha256"] == hashlib.sha256(pkg_path.read_bytes()).hexdigest()
        with zipfile.ZipFile(pkg_path, "r") as zf:
            manifest = json.loads(zf.read("plugin.json").decode("utf-8"))
            reqs = {
                req
                for src in manifest.get("sources", [])
                for req in src.get("requires", [])
            }
            assert "playback.audio@1" in reqs
            assert "auth@1" not in reqs

    # Verify structured ordering: all audio extensions appear before platform extensions
    categories = [item["category"] for item in index["plugins"]]
    assert categories.index("platform") > max(
        i for i, c in enumerate(categories) if c == "audio"
    )
    assert entries["glassmusic-audio-bilibili"]["recommended"] is True
    assert entries["glassmusic-audio-kuwo"]["recommended"] is True
    assert entries["glassmusic-audio-youtube"]["recommended"] is False
    assert entries["glassmusic-audio-piped"]["deprecated"] is True
    assert entries["glassmusic-aggregator"]["tag"] == "轻量聚合兜底"
