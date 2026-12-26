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


def test_m1_layout_metrics_non_overlap_and_revision_driven_font_refresh():
    governance_doc = ROOT / "docs" / "GLASSREAD_MODULAR_GOVERNANCE.md"
    assert governance_doc.exists(), "Missing modular governance specification"
    doc_text = governance_doc.read_text(encoding="utf-8")
    for marker in ["M1", "M2", "M3", "M4", "M5", "M6", "Readium", "Legado"]:
        assert marker in doc_text

    pagination_code = (GLASSREAD / "Reader" / "TextPaginationEngine.swift").read_text(encoding="utf-8")
    assert "struct ReaderLayoutMetrics" in pagination_code
    assert "lastPageWithReviewTextHeight" in pagination_code
    assert "measureUsedHeight(" in pagination_code
    assert "paginationRevision: UUID" in pagination_code

    page_vc_code = (GLASSREAD / "Reader" / "ReaderPageViewController.swift").read_text(encoding="utf-8")
    assert "headerLabel.heightAnchor.constraint(equalToConstant: ReaderLayoutMetrics.headerHeight)" in page_vc_code
    assert "textViewBottomToReviewConstraint" in page_vc_code
    assert "textViewBottomToFooterConstraint" in page_vc_code
    assert "headerLabel.setContentHuggingPriority(.required, for: .vertical)" in page_vc_code

    host_code = (GLASSREAD / "Reader" / "PageTurnContainerView.swift").read_text(encoding="utf-8")
    assert "paginationRevision: UUID" in host_code
    assert "self.paginationRevision != incomingSliceRevision" in host_code
    assert "refreshActivePageInPlace()" in host_code

    sheets_code = (GLASSREAD / "Reader" / "ReaderMenuSheets.swift").read_text(encoding="utf-8")
    assert "struct ReaderAppearanceDock" in sheets_code
    assert "stepFontSize(by: -1)" in sheets_code
    assert "stepFontSize(by: 1)" in sheets_code
    assert "ReaderTypographyPreset.allCases" in sheets_code

    reader_code = (GLASSREAD / "Reader" / "ReaderView.swift").read_text(encoding="utf-8")
    assert "ReaderAppearanceDock(" in reader_code
    assert "currentLayoutMetrics" in reader_code
    assert "paginationRevision = revision" in reader_code

    swift_tests = (ROOT / "GlassReadTests" / "GlassReadCoreTests.swift").read_text(encoding="utf-8")
    assert "testSparseLastPageHeaderStaysPinnedAndReviewButtonNeverOverlapsText" in swift_tests
    assert "testPaginationReservesSpaceForChapterReviewOnLastPage" in swift_tests
    assert "testFontSizeChangeWithIdenticalPageCountStillRefreshesHostPage" in swift_tests


def test_m2_fanqie_scroll_seamless_deck_tap_zones_brightness_and_catalog_search():
    settings_code = (GLASSREAD / "Models" / "ReaderSettings.swift").read_text(encoding="utf-8")
    assert "enum ReaderTapZoneMode" in settings_code
    assert "case fanqieSingleHand" in settings_code
    assert "func resolveAction(" in settings_code
    assert "followSystemBrightness" in settings_code
    assert "keepScreenAwake" in settings_code
    assert "extraLowLightDimOpacity" in settings_code

    pagination_code = (GLASSREAD / "Reader" / "TextPaginationEngine.swift").read_text(encoding="utf-8")
    assert "enum ReaderChapterWindowNavigator" in pagination_code
    assert "nextReadableIndex(" in pagination_code
    assert "filterChapters(" in pagination_code

    host_code = (GLASSREAD / "Reader" / "PageTurnContainerView.swift").read_text(encoding="utf-8")
    assert "prevChapterLastPage: ReaderPageSlice?" in host_code
    assert "nextChapterFirstPage: ReaderPageSlice?" in host_code
    assert "settings.tapZoneMode.resolveAction(" in host_code
    assert "DispatchQueue.main.async { [weak self] in self?.onRequestNextChapter?() }" not in host_code
    assert "DispatchQueue.main.async { [weak self] in self?.onRequestPrevChapter?() }" not in host_code

    reader_code = (GLASSREAD / "Reader" / "ReaderView.swift").read_text(encoding="utf-8")
    assert "scrollChapterIndices" in reader_code
    assert "appendNextScrollChapterIfNeeded(" in reader_code
    assert "prependPreviousScrollChapter(" in reader_code
    assert "applyReaderDisplayEnvironment()" in reader_code
    assert "restoreReaderDisplayEnvironment()" in reader_code
    assert "chapterPagesCache" in reader_code

    sheets_code = (GLASSREAD / "Reader" / "ReaderMenuSheets.swift").read_text(encoding="utf-8")
    assert ".searchable(text: $searchText" in sheets_code
    assert "定位当前" in sheets_code
    assert "ReaderTapZoneMode.allCases" in sheets_code
    assert "keepScreenAwake" in sheets_code

    swift_tests = (ROOT / "GlassReadTests" / "GlassReadCoreTests.swift").read_text(encoding="utf-8")
    assert "testTapZoneModesResolveStandardFanqieAndLeftHandCorrectly" in swift_tests
    assert "testReaderSettingsBackwardCompatibleDecodingAndLowLightDimming" in swift_tests
    assert "testChapterWindowNavigatorSkipsVolumesAndFiltersCatalogQueries" in swift_tests
    assert "testPageTurnHostSeamlessAdjacentChapterDataSourceDoesNotSpeculativelyJump" in swift_tests


def test_m3_three_tier_cache_cover_cache_single_flight_and_keychain_vault():
    keychain_file = GLASSREAD / "Services" / "KeychainVault.swift"
    cover_cache_file = GLASSREAD / "Services" / "CoverImageCache.swift"
    assert keychain_file.exists()
    assert cover_cache_file.exists()

    cache_code = (GLASSREAD / "Services" / "OfflineCacheService.swift").read_text(encoding="utf-8")
    for marker in [
        "enum ChapterCacheTier",
        "enum ChapterContentValidator",
        "actor ChapterFetchCoordinator",
        "class NetworkPathGuard",
        "isExcludedFromBackup = true",
        "enforceTemporaryQuota()",
        "clearTemporaryCache()",
        "invalidateChapter(",
        "wifiOnlyBatchDownload",
        "autoPrefetchAheadCount",
    ]:
        assert marker in cache_code, f"Missing M3 cache capability: {marker}"

    cover_view = (GLASSREAD / "UI" / "BookCoverView.swift").read_text(encoding="utf-8")
    assert "CoverMemoryCache.shared" in cover_view
    assert "CoverImageCache.shared" in cover_view
    assert "AsyncImage(" not in cover_view

    source_cfg = (GLASSREAD / "Models" / "SourceConfig.swift").read_text(encoding="utf-8")
    assert "KeychainVault.save(" in source_cfg
    assert "KeychainVault.load(" in source_cfg

    backup_svc = (GLASSREAD / "Services" / "BackupWebDAVService.swift").read_text(encoding="utf-8")
    assert "KeychainVault.AccountKey.webdavPassword" in backup_svc

    reader_code = (GLASSREAD / "Reader" / "ReaderView.swift").read_text(encoding="utf-8")
    assert "ChapterFetchCoordinator.shared.fetchChapter(" in reader_code
    assert "forceRefreshCurrentChapter()" in reader_code
    assert "刷新本章" in reader_code

    cache_ui = (GLASSREAD / "UI" / "BackupAndCacheView.swift").read_text(encoding="utf-8")
    assert "永久离线书库 (L3)" in cache_ui
    assert "临时浏览缓存 (L2)" in cache_ui
    assert "清理临时与封面缓存" in cache_ui
    assert "wifiOnlyBatchDownload" in cache_ui

    swift_tests = (ROOT / "GlassReadTests" / "GlassReadCoreTests.swift").read_text(encoding="utf-8")
    assert "testDirtyChapterValidatorBlocksEmptyAndPlaceholderContent" in swift_tests
    assert "testThreeTierCacheSeparatesTemporaryAndPermanentAndSupportsForceInvalidate" in swift_tests
    assert "testChapterFetchCoordinatorSingleFlightDeduplicatesConcurrentRequests" in swift_tests
    assert "testCoverImageCacheStoresReadsAndClearsDiskEntries" in swift_tests



