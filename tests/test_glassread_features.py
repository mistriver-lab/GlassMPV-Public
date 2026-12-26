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
