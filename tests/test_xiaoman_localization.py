import json
import plistlib
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
REQUIRED_LANGS = {"zh-Hans", "zh-Hant", "en"}


def _load_xcstrings(rel_path: str) -> dict:
    path = ROOT / rel_path
    assert path.is_file(), f"Missing String Catalog: {rel_path}"
    data = json.loads(path.read_text(encoding="utf-8"))
    assert data.get("version") == "1.0"
    assert data.get("sourceLanguage") == "zh-Hans"
    return data


def test_info_plist_xcstrings_complete_and_renamed_to_xiaoman():
    data = _load_xcstrings("GlassMusicResources/InfoPlist.xcstrings")
    strings = data["strings"]
    assert "CFBundleDisplayName" in strings
    assert "NSPhotoLibraryAddUsageDescription" in strings

    display_locs = strings["CFBundleDisplayName"]["localizations"]
    assert display_locs["zh-Hans"]["stringUnit"]["value"] == "小满"
    assert display_locs["zh-Hant"]["stringUnit"]["value"] == "小滿"
    assert display_locs["en"]["stringUnit"]["value"] == "Xiaoman"

    for key, entry in strings.items():
        locs = entry.get("localizations", {})
        assert REQUIRED_LANGS.issubset(locs.keys()), f"{key} missing languages"
        for lang in REQUIRED_LANGS:
            val = locs[lang]["stringUnit"]["value"].strip()
            assert val, f"{key} has empty translation for {lang}"


def test_localizable_xcstrings_tri_lingual_coverage():
    data = _load_xcstrings("GlassMusicResources/Localizable.xcstrings")
    strings = data["strings"]
    assert len(strings) >= 120, "Localizable.xcstrings should cover core UI, Siri, and Xiaoman copy"

    for key, entry in strings.items():
        locs = entry.get("localizations", {})
        missing = REQUIRED_LANGS - set(locs.keys())
        assert not missing, f"Key {key!r} missing languages: {missing}"
        for lang in REQUIRED_LANGS:
            unit = locs[lang].get("stringUnit", {})
            assert unit.get("state") == "translated", f"Key {key!r} ({lang}) not marked translated"
            assert unit.get("value", "").strip(), f"Key {key!r} ({lang}) is empty"


def test_glassmusic_info_plist_and_project_yml_localization_wired():
    plist_path = ROOT / "GlassMusicSources" / "Info.plist"
    plist = plistlib.loads(plist_path.read_bytes())
    assert plist["CFBundleDisplayName"] == "小满"
    assert plist["CFBundleDevelopmentRegion"] == "zh-Hans"
    assert set(plist["CFBundleLocalizations"]) >= REQUIRED_LANGS

    yml = (ROOT / "project.yml").read_text(encoding="utf-8")
    assert "developmentLanguage: zh-Hans" in yml
    assert "GlassMusicResources/Localizable.xcstrings" in yml
    assert "GlassMusicResources/InfoPlist.xcstrings" in yml


def test_xiaoman_app_icon_and_emblem_assets_valid():
    icon_path = ROOT / "GlassMusicResources" / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon-1024.png"
    assert icon_path.is_file()
    with Image.open(icon_path) as img:
        assert img.format == "PNG"
        assert img.size == (1024, 1024)

    emblem_dir = ROOT / "GlassMusicResources" / "Assets.xcassets" / "XiaomanEmblem.imageset"
    assert (emblem_dir / "Contents.json").is_file()
    assert (emblem_dir / "XiaomanEmblem@2x.png").is_file()
    assert (emblem_dir / "XiaomanEmblem@3x.png").is_file()


def test_no_unmasked_qq_uin_in_music_plugin_logs():
    src = (ROOT / "GlassMusicSources" / "Services" / "MusicPluginSystem.swift").read_text(encoding="utf-8")
    assert "for uin=\\(uin)" not in src
    assert "QQMusicSyncPlugin.maskedUIN(uin)" in src
