from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GLASSREAD = ROOT / "GlassReadSources"


def test_bookshelf_refresh_fixes_blank_gap_and_cancellation():
    code = (GLASSREAD / "UI" / "BookshelfView.swift").read_text(encoding="utf-8")
    assert "shelfScrollRoot" in code
    assert "triggerSyncDetached()" in code
    assert "isCancellationError(" in code
    assert "activeSyncTask" in code


def test_account_settings_keyboard_dismiss_and_new_entries():
    code = (GLASSREAD / "UI" / "AccountWebLoginView.swift").read_text(encoding="utf-8")
    assert "@FocusState private var focusedField" in code
    assert ".scrollDismissesKeyboard(.interactively)" in code
    assert "ToolbarItemGroup(placement: .keyboard)" in code
    assert "resignFirstResponder" in code
    assert "BookSourceManagerView(" in code
    assert "SubscriptionCenterView(" in code
    assert "DiagnosticsLogView(" in code


def test_legado_source_subscription_and_diagnostics_modules_exist():
    required = [
        GLASSREAD / "Models" / "BookSourceModels.swift",
        GLASSREAD / "Models" / "SubscriptionStore.swift",
        GLASSREAD / "Network" / "LegadoRuleEngine.swift",
        GLASSREAD / "Services" / "ReadDiagnosticsLogger.swift",
        GLASSREAD / "UI" / "BookSourceManagerView.swift",
        GLASSREAD / "UI" / "SubscriptionCenterView.swift",
        GLASSREAD / "UI" / "DiagnosticsLogView.swift",
    ]
    for path in required:
        assert path.exists(), f"Missing GlassRead module: {path}"
        content = path.read_text(encoding="utf-8")
        assert len(content) > 500, f"Module unexpectedly short: {path}"


def test_glassread_app_wires_source_and_subscription_stores():
    code = (GLASSREAD / "App" / "GlassReadApp.swift").read_text(encoding="utf-8")
    assert "bookSourceStore = BookSourceStore()" in code
    assert "subscriptionStore = SubscriptionStore()" in code
    assert "bookSourceStore: bookSourceStore" in code
    assert "subscriptionStore: subscriptionStore" in code


def test_fanqie_writeback_progress_and_bookshelf_sync_wired():
    sync_code = (GLASSREAD / "Network" / "FanqieSyncService.swift").read_text(encoding="utf-8")
    assert "https://fanqienovel.com/api/reader/book/update_progress" in sync_code
    assert "https://fanqienovel.com/reading/bookapi/bookshelf/add/v:version/" in sync_code
    assert "https://fanqienovel.com/reading/bookapi/bookshelf/delete/v:version/?aid=1967" in sync_code
    assert "x-secsdk-csrf-token" in sync_code
    assert "passport_csrf_token" in sync_code

    config_code = (GLASSREAD / "Models" / "SourceConfig.swift").read_text(encoding="utf-8")
    assert "fanqieFullCookie" in config_code
    assert "effectiveFanqieCookie" in config_code
    assert "decodeIfPresent" in config_code

    detail_code = (GLASSREAD / "UI" / "BookDetailView.swift").read_text(encoding="utf-8")
    assert "addToBookshelf(" in detail_code
    assert "removeFromBookshelf(" in detail_code

    reader_code = (GLASSREAD / "Reader" / "ReaderView.swift").read_text(encoding="utf-8")
    assert "fullCookie: acc.effectiveFanqieCookie" in reader_code
    assert "chapterIndex: chapterIndex" in reader_code
