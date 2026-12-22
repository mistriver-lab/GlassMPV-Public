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
