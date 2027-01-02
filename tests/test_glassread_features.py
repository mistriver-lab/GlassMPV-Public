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


def test_typography_fonts_page_turn_animations_and_progress_sync_fixes():
    settings_code = (GLASSREAD / "Models" / "ReaderSettings.swift").read_text(encoding="utf-8")
    assert "HiraMinProN-W3" in settings_code
    assert "HiraginoSans-W3" in settings_code
    assert "PingFangSC-Light" in settings_code
    assert "class ReaderDynamicFontDownloader" in settings_code
    assert "CTFontDescriptorMatchFontDescriptorsWithProgressHandler" in settings_code

    sheets_code = (GLASSREAD / "Reader" / "ReaderMenuSheets.swift").read_text(encoding="utf-8")
    assert "bottomSafeArea: CGFloat" in sheets_code
    assert "ensureFontAvailableIfNeeded(" in sheets_code
    assert "max(18, bottomSafeArea + 10)" in sheets_code

    host_code = (GLASSREAD / "Reader" / "PageTurnContainerView.swift").read_text(encoding="utf-8")
    assert "for gesture in pvc.gestureRecognizers where gesture is UITapGestureRecognizer" in host_code
    assert "isAnimatingPageTurn" in host_code
    assert "flushDeferredUpdatesAfterAnimation()" in host_code
    assert "attachCoverDimOverlay(" in host_code

    page_vc_code = (GLASSREAD / "Reader" / "ReaderPageViewController.swift").read_text(encoding="utf-8")
    assert "class NonBlockingReaderTextView" in page_vc_code

    reader_code = (GLASSREAD / "Reader" / "ReaderView.swift").read_text(encoding="utf-8")
    assert ".allowsHitTesting(interactionState.allowsPageInteraction)" in reader_code
    assert "adjacentRepaginateTask" in reader_code
    assert "ReaderDynamicFontDownloader.didFinishDownloadingNotification" in reader_code

    dhl_code = (GLASSREAD / "Network" / "DahuilangClient.swift").read_text(encoding="utf-8")
    assert "fetchRawDataWithFailover(" in dhl_code
    assert "isDahuilangSuccessResponse(" in dhl_code

    fanqie_code = (GLASSREAD / "Network" / "FanqieSyncService.swift").read_text(encoding="utf-8")
    assert "client.fetchRawDataWithFailover(" in fanqie_code
    assert "isFanqieSuccessResponse(" in fanqie_code

    shelf_code = (GLASSREAD / "Models" / "BookshelfStore.swift").read_text(encoding="utf-8")
    assert "inferredChapterIndex(fromTitle:" in shelf_code

    swift_tests = (ROOT / "GlassReadTests" / "GlassReadCoreTests.swift").read_text(encoding="utf-8")
    assert "testFontStyleCandidatesIncludeGuaranteedIOSBuiltInCJKFonts" in swift_tests
    assert "testPageTurnHostDisablesBuiltInPageViewControllerTapInCurlAndSlideModes" in swift_tests
    assert "testCloudProgressMergeAdoptsRemoteTitleProgressWhenLocalOnlyAtChapterZero" in swift_tests
    assert "testCloudResponseSuccessHelpersAcceptFlexibleCodes" in swift_tests
    assert "testDahuilangEncodeQueryValueEscapesReservedCharacters" in swift_tests

    search_code = (GLASSREAD / "UI" / "SearchView.swift").read_text(encoding="utf-8")
    assert "alwaysVisibleSearchBar" in search_code
    assert "activeSearchTask" in search_code
    assert "searchEnabledSources(" in search_code
    assert "切换全源搜索" in search_code
    assert "searchHistory" in search_code


def test_oled_eye_care_purifier_bookmarks_and_volume_turner():
    settings_code = (GLASSREAD / "Models" / "ReaderSettings.swift").read_text(encoding="utf-8")
    for marker in [
        "case oledCharcoal",
        "case oledPureBlack",
        "oledAntiFlickerEnabled",
        "oledHardwareBrightnessFloor",
        "oledWhitePointReduction",
        "warmColorFilterStrength",
        "resolvedHardwareBrightness(",
        "applyOLEDEyeCarePreset(",
        "eyeRestReminderMinutes",
        "purifyContentEnabled",
        "traditionalChineseEnabled",
        "volumeKeyPageTurnEnabled",
    ]:
        assert marker in settings_code, f"Missing OLED/polish setting: {marker}"

    pagination_code = (GLASSREAD / "Reader" / "TextPaginationEngine.swift").read_text(encoding="utf-8")
    assert "enum ReaderContentPurifier" in pagination_code
    assert "CFStringTransform(" in pagination_code

    service_file = GLASSREAD / "Services" / "ReaderBookmarkAndVolumeService.swift"
    assert service_file.exists()
    service_code = service_file.read_text(encoding="utf-8")
    assert "class ReaderBookmarkStore" in service_code
    assert "class VolumeButtonPageTurner" in service_code

    reader_code = (GLASSREAD / "Reader" / "ReaderView.swift").read_text(encoding="utf-8")
    assert "warmFilterOverlayOpacity" in reader_code
    assert "showEyeRestBanner" in reader_code
    assert "toggleCurrentPageBookmark()" in reader_code
    assert "configureVolumeButtonPageTurner()" in reader_code

    sheets_code = (GLASSREAD / "Reader" / "ReaderMenuSheets.swift").read_text(encoding="utf-8")
    assert "OLED护眼" in sheets_code
    assert "书签(" in sheets_code
    assert "正文智能净化" in sheets_code
    assert "音量键翻页" in sheets_code

    swift_tests = (ROOT / "GlassReadTests" / "GlassReadCoreTests.swift").read_text(encoding="utf-8")
    assert "testOLEDEyeCarePresetKeepsHardwareFloorAndAppliesSoftwareDimmingAndWarmFilter" in swift_tests


def test_fanqie_base64_book_id_decoding_and_dahuilang_shelf_get_first():
    fanqie_code = (GLASSREAD / "Network" / "FanqieSyncService.swift").read_text(encoding="utf-8")
    assert "func resolveFanqieNumericId(" in fanqie_code
    assert "let resolvedBookId = Self.resolveFanqieNumericId(bookId)" in fanqie_code
    assert "let resolvedItemId = Self.resolveFanqieNumericId(itemId)" in fanqie_code
    assert "func isCancellationError(" in fanqie_code
    assert "if Self.isCancellationError(error)" in fanqie_code

    dhl_code = (GLASSREAD / "Network" / "DahuilangClient.swift").read_text(encoding="utf-8")
    get_idx = dhl_code.index('("/get_book_shelf", "GET")')
    post_idx = dhl_code.index('("/get_book_shelf", "POST")')
    assert get_idx < post_idx, "GET /get_book_shelf must precede POST to avoid 404 failover storms"

    swift_tests = (ROOT / "GlassReadTests" / "GlassReadCoreTests.swift").read_text(encoding="utf-8")
    assert "testFanqieResolveNumericIdDecodesBase64AndPreservesPlainNumbers" in swift_tests


def test_cloud_progress_never_uses_latest_chapter_and_fetches_official_fanqie_progress():
    dhl_code = (GLASSREAD / "Network" / "DahuilangClient.swift").read_text(encoding="utf-8")
    # parseCloudProgress must not treat last_chapter_item_id / last_chapter_title as reading progress
    progress_block = dhl_code[dhl_code.index("func parseCloudProgress("):dhl_code.index("private nonisolated static func extractDictArray")]
    assert '"last_chapter_item_id"' not in progress_block
    assert '"last_chapter_title"' not in progress_block
    assert '"last_chapter_index"' not in progress_block

    fanqie_code = (GLASSREAD / "Network" / "FanqieSyncService.swift").read_text(encoding="utf-8")
    assert "func fetchOfficialBookshelfProgress(" in fanqie_code
    assert "func parseOfficialBookshelfProgress(" in fanqie_code
    assert "https://fanqienovel.com/reading/bookapi/bookshelf/info/v:version/" in fanqie_code

    shelf_view = (GLASSREAD / "UI" / "BookshelfView.swift").read_text(encoding="utf-8")
    assert "fetchOfficialBookshelfWithDiagnostics(" in shelf_view
    assert "resolveFanqieNumericId(" in shelf_view

    shelf_store = (GLASSREAD / "Models" / "BookshelfStore.swift").read_text(encoding="utf-8")
    assert "localLooksPollutedByLatestChapter" in shelf_store

    swift_tests = (ROOT / "GlassReadTests" / "GlassReadCoreTests.swift").read_text(encoding="utf-8")
    assert "testParseCloudProgressIgnoresLatestChapterMetadataAndOfficialProgressCorrectsPollutedEntry" in swift_tests


def test_instant_no_animation_page_turn_mode_wired():
    settings_code = (GLASSREAD / "Models" / "ReaderSettings.swift").read_text(encoding="utf-8")
    assert 'case none = "none"' in settings_code
    assert 'case .none: return "无动画"' in settings_code

    host_code = (GLASSREAD / "Reader" / "PageTurnContainerView.swift").read_text(encoding="utf-8")
    assert "case .cover, .scroll, .none:" in host_code
    assert "settings.pageTurnMode == .none" in host_code
    assert "replaceCoverTopImmediately(" in host_code

    swift_tests = (ROOT / "GlassReadTests" / "GlassReadCoreTests.swift").read_text(encoding="utf-8")
    assert "testPageTurnModeIncludesInstantNoAnimationMode" in swift_tests



    assert "testReaderContentPurifierStripsDuplicateTitleAdsAndConvertsTraditionalChinese" in swift_tests
    assert "testReaderBookmarkStoreTogglesAndPersistsBookmarks" in swift_tests


def test_bookshelf_batch_management_pagination_sync_and_design_system():
    design_sys = GLASSREAD / "UI" / "GlassReadDesignSystem.swift"
    assert design_sys.exists(), "Missing GlassReadDesignSystem.swift"
    ds_code = design_sys.read_text(encoding="utf-8")
    assert "enum GlassReadPalette" in ds_code
    assert "func glassCard(" in ds_code
    assert "struct GlassEmptyStateView" in ds_code
    assert "struct GlassIconBadge" in ds_code

    shelf_store = (GLASSREAD / "Models" / "BookshelfStore.swift").read_text(encoding="utf-8")
    for marker in [
        "enum BookshelfSortOrder",
        "func removeBooks(ids:",
        "func setPinned(",
        "func moveBooks(ids:",
        "func createCustomGroup(",
        "func deleteCustomGroup(",
        "forceAdoptRemote: Bool",
    ]:
        assert marker in shelf_store, f"Missing BookshelfStore batch/sync API: {marker}"

    fanqie_code = (GLASSREAD / "Network" / "FanqieSyncService.swift").read_text(encoding="utf-8")
    for marker in [
        "func fetchAllBookshelfPages(",
        "func fetchAllHistoryPages(",
        "func fetchOfficialBookshelfWithDiagnostics(",
        "func removeBooksFromBookshelf(",
        "struct FanqieOfficialShelfResult",
    ]:
        assert marker in fanqie_code, f"Missing FanqieSyncService upgrade: {marker}"

    shelf_view = (GLASSREAD / "UI" / "BookshelfView.swift").read_text(encoding="utf-8")
    for marker in [
        "isSelectionMode",
        "selectedBookIds",
        "batchActionDock",
        "batchGroupPickerSheet",
        "continueReadingHeroCard(",
        "performBatchDelete(",
        "performBatchOfflineCache(",
        "pushAllLocalProgressToCloud()",
        "强制以云端进度覆盖本地",
    ]:
        assert marker in shelf_view, f"Missing BookshelfView batch/UX feature: {marker}"

    swift_tests = (ROOT / "GlassReadTests" / "GlassReadCoreTests.swift").read_text(encoding="utf-8")
    assert "testBookshelfBatchOperationsGroupsPinDeleteAndSorting" in swift_tests
    assert "testCrossEncodingBookIdDeduplicationAndForceAdoptRemoteProgress" in swift_tests


def test_fanqie_official_full_shelf_protocol_order_and_pruning():
    fanqie_code = (GLASSREAD / "Network" / "FanqieSyncService.swift").read_text(encoding="utf-8")
    for marker in [
        "https://fanqienovel.com/reading/bookapi/bookshelf/info/v:version/",
        "https://fanqienovel.com/api/reader/book/progress",
        "https://fanqienovel.com/reading/bookapi/read_history/list/v:version/",
        "https://fanqienovel.com/api/bookshelf/multidetail",
        "https://fanqienovel.com/api/book/simple/info",
        "func encodeDahuilangFanqieBookId(",
        "func parseOfficialShelfMetadata(",
        "func parseOfficialReaderProgress(",
        "func parseOfficialMultiDetailRecords(",
        "real_chapter_order",
    ]:
        assert marker in fanqie_code, f"Missing official Fanqie shelf protocol marker: {marker}"

    # Must not keep obsolete 404 endpoints
    assert "https://fanqienovel.com/api/bookshelf/book_shelf_info/v1/" not in fanqie_code
    assert "https://fanqienovel.com/api/user/bookshelf/v1/" not in fanqie_code

    dhl_code = (GLASSREAD / "Network" / "DahuilangClient.swift").read_text(encoding="utf-8")
    assert "FanqieSyncService.encodeDahuilangFanqieBookId(bookId)" in dhl_code

    store_code = (GLASSREAD / "Models" / "BookshelfStore.swift").read_text(encoding="utf-8")
    for marker in [
        "fallbackOrderDate",
        "func pruneRemovedFanqieShelfEntries(",
        "func deduplicateEntries(",
        "lastOperateAt",
    ]:
        assert marker in store_code, f"Missing BookshelfStore order/pruning guardrail: {marker}"

    shelf_view = (GLASSREAD / "UI" / "BookshelfView.swift").read_text(encoding="utf-8")
    assert "Array(mergedMap.values)" not in shelf_view, "Must never scramble shelf order via Dictionary.values"
    assert "pruneRemovedFanqieShelfEntries(" in shelf_view

    swift_tests = (ROOT / "GlassReadTests" / "GlassReadCoreTests.swift").read_text(encoding="utf-8")
    assert "testFanqieEncodeAndDecodeBookIdRoundTrip" in swift_tests
    assert "testParseOfficialShelfMetadataProgressAndMultiDetail" in swift_tests
    assert "testBookshelfPreservesCloudOrderCalibratesStaleTimestampsAndPrunesGhostHistory" in swift_tests


def test_swift6_nonisolated_coretext_and_objc_callbacks():
    settings_code = (GLASSREAD / "Models" / "ReaderSettings.swift").read_text(encoding="utf-8")
    assert "private func matchCoreTextFontOffMainActor(" in settings_code
    assert "CTFontDescriptorMatchFontDescriptorsWithProgressHandler(" in settings_code

    # Ensure CTFontDescriptorMatchFontDescriptorsWithProgressHandler is NEVER called inline inside @MainActor ReaderDynamicFontDownloader
    downloader_idx = settings_code.index("public final class ReaderDynamicFontDownloader")
    downloader_body = settings_code[downloader_idx:]
    assert "CTFontDescriptorMatchFontDescriptorsWithProgressHandler" not in downloader_body, (
        "CoreText progress handler must be invoked outside @MainActor to avoid Swift 6 _dispatch_assert_queue_fail crash"
    )
    assert "matchCoreTextFontOffMainActor(" in downloader_body

    volume_code = (GLASSREAD / "Services" / "ReaderBookmarkAndVolumeService.swift").read_text(encoding="utf-8")
    assert "private func observeAudioSessionOutputVolume(" in volume_code
    volume_cls_idx = volume_code.index("public final class VolumeButtonPageTurner")
    assert "session.observe(" not in volume_code[volume_cls_idx:]

    tts_code = (GLASSREAD / "Services" / "TTSService.swift").read_text(encoding="utf-8")
    assert "private func registerRemoteCommandHandler(" in tts_code

    swift_tests = (ROOT / "GlassReadTests" / "GlassReadCoreTests.swift").read_text(encoding="utf-8")
    assert "testDynamicFontDownloaderCoreTextCallbackDoesNotCrashMainActorIsolation" in swift_tests


def test_reader_hud_liquid_glass_layout_and_non_wrapping_pills():
    ds_code = (GLASSREAD / "UI" / "GlassReadDesignSystem.swift").read_text(encoding="utf-8")
    for marker in [
        "struct GlassReadPressButtonStyle",
        "struct GlassReadEdgeScrim",
        "func glassReadLiquidSurface<",
    ]:
        assert marker in ds_code, f"Missing Liquid Glass design primitive: {marker}"

    reader_code = (GLASSREAD / "Reader" / "ReaderView.swift").read_text(encoding="utf-8")
    for marker in [
        "enum ReaderHUDMetrics",
        "hudTopGlassCluster",
        "hudBottomGlassCluster",
        "GlassEffectContainer(",
        ".glassEffect(.regular.interactive(), in: .circle)",
        ".glassEffect(.regular.interactive(), in: .capsule)",
        ".glassEffect(.regular, in: .capsule)",
        ".glassEffect(.regular, in: .rect(cornerRadius: 24))",
        "GlassReadEdgeScrim(",
        "scrubbingChapterIndex",
        "onEditingChanged:",
        ".fixedSize(horizontal: true, vertical: false)",
    ]:
        assert marker in reader_code, f"Missing ReaderView Liquid Glass HUD marker: {marker}"

    # Must never regress to flat edge-to-edge ultraThinMaterial slabs in ReaderView
    assert ".background(.ultraThinMaterial" not in reader_code, (
        "ReaderView HUD and TTS bar must use iOS 26 Liquid Glass (.glassEffect) instead of flat ultraThinMaterial slabs"
    )

    sheets_code = (GLASSREAD / "Reader" / "ReaderMenuSheets.swift").read_text(encoding="utf-8")
    assert ".glassEffect(.regular, in: .rect(cornerRadius: 28))" in sheets_code
    assert ".background(\n            .ultraThinMaterial," not in sheets_code

    swift_tests = (ROOT / "GlassReadTests" / "GlassReadCoreTests.swift").read_text(encoding="utf-8")
    assert "testReaderHUDMetricsClampingProgressAndSubtitleFormatting" in swift_tests


def test_reader_interaction_contract_more_settings_sheet_and_edge_hud_animation():
    spec_doc = ROOT / "docs" / "READER_INTERACTION_SPEC.md"
    assert spec_doc.exists(), "Missing READER_INTERACTION_SPEC.md benchmark contract"
    spec_text = spec_doc.read_text(encoding="utf-8")
    for marker in ["微信读书", "番茄小说", "Apple Books", "ReaderInteractionState", "ReaderMoreSettingsSheet"]:
        assert marker in spec_text

    contract_file = GLASSREAD / "Reader" / "ReaderInteractionContract.swift"
    assert contract_file.exists(), "Missing ReaderInteractionContract.swift"
    contract_code = contract_file.read_text(encoding="utf-8")
    for marker in [
        "enum ReaderOverlayMode",
        "enum ReaderModalSheet",
        "struct ReaderInteractionState",
        "var allowsPageInteraction: Bool",
        "func allowsVolumePageTurn(",
        "mutating func openMoreSettingsSheet()",
        "mutating func finishNavigationToReading()",
        "static func shouldToggleMenuForScrollTap(",
    ]:
        assert marker in contract_code, f"Missing interaction contract API: {marker}"

    host_code = (GLASSREAD / "Reader" / "PageTurnContainerView.swift").read_text(encoding="utf-8")
    for marker in [
        "public let isInteractionLocked: Bool",
        "private func applyInteractionLockState()",
        "private func cancelInFlightCoverPanIfNeeded()",
        "guard !isInteractionLocked else { return false }",
        "scrollView.isScrollEnabled = enabled",
    ]:
        assert marker in host_code, f"Missing UIKit interaction lock marker: {marker}"

    sheets_code = (GLASSREAD / "Reader" / "ReaderMenuSheets.swift").read_text(encoding="utf-8")
    assert "struct ReaderMoreSettingsSheet" in sheets_code
    assert "public let onOpenMoreSettings: () -> Void" in sheets_code
    assert "showMoreOptions" not in sheets_code, "Inline collapsing showMoreOptions ScrollView must stay replaced by native sheet"

    reader_code = (GLASSREAD / "Reader" / "ReaderView.swift").read_text(encoding="utf-8")
    for marker in [
        "@State private var interactionState = ReaderInteractionState()",
        "isInteractionLocked: !interactionState.allowsPageInteraction",
        ".scrollDisabled(!interactionState.allowsPageInteraction)",
        "readerOverlayDismissBackdrop",
        "ReaderMoreSettingsSheet(settingsStore: settingsStore)",
        ".presentationBackgroundInteraction(.enabled(upThrough: .medium))",
        ".offset(y: isVisible ? 0 : -topTravel)",
        ".offset(y: isVisible ? 0 : bottomTravel)",
        ".persistentSystemOverlays(interactionState.hidesSystemHomeIndicator ? .hidden : .automatic)",
    ]:
        assert marker in reader_code, f"Missing ReaderView interaction/animation guard: {marker}"

    swift_tests = (ROOT / "GlassReadTests" / "GlassReadCoreTests.swift").read_text(encoding="utf-8")
    assert "testReaderInteractionStateLocksGesturesAcrossMenuAppearanceAndMoreSettings" in swift_tests
    assert "testPageTurnHostLocksAllTapPanAndPageViewGesturesWhenMenuIsOpen" in swift_tests


def test_multi_bookstore_discover_home_adaptation():
    models_code = (GLASSREAD / "Models" / "ReadModels.swift").read_text(encoding="utf-8")
    assert "public let section: String" in models_code

    dhl_code = (GLASSREAD / "Network" / "DahuilangClient.swift").read_text(encoding="utf-8")
    for marker in [
        "cleanDiscoverSectionTitle(",
        "resolvedDiscoverPath(categoryUrl:",
        "source: String = \"番茄\"",
        "defaultSource: source",
    ]:
        assert marker in dhl_code, f"Missing multi-bookstore DahuilangClient marker: {marker}"

    discover_code = (GLASSREAD / "UI" / "FanqieDiscoverView.swift").read_text(encoding="utf-8")
    for marker in [
        "struct DiscoverStoreProfile",
        "sourceQuickSwitcherStrip",
        "sectionStrip",
        "DiscoverStoreProfile.filterCategories(",
        "DiscoverStoreProfile.orderedSections(",
        "当前分类暂无书目",
    ]:
        assert marker in discover_code, f"Missing multi-bookstore discover UI marker: {marker}"

    cover_code = (GLASSREAD / "UI" / "BookCoverView.swift").read_text(encoding="utf-8")
    assert "nonisolated static func formattedScoreBadge(" in cover_code

    swift_tests = (ROOT / "GlassReadTests" / "GlassReadCoreTests.swift").read_text(encoding="utf-8")
    assert "testDiscoverStoreProfileSectionFilteringAndURLPathEncodingAcrossAllBookstores" in swift_tests
    assert "testBookCoverScoreBadgeFormattingHandlesNumericPopularityAndRankText" in swift_tests


def test_cross_page_continuation_indent_zoom_transitions_edge_pop_and_discover_resilience():
    pagination_code = (GLASSREAD / "Reader" / "TextPaginationEngine.swift").read_text(encoding="utf-8")
    assert "func normalizedPageSliceAttributedText(" in pagination_code
    assert "adjusted.firstLineHeadIndent = 0" in pagination_code
    assert r'\u{2060}\u{00A0}[\(countLabel)]' in pagination_code

    page_vc_code = (GLASSREAD / "Reader" / "ReaderPageViewController.swift").read_text(encoding="utf-8")
    assert "NonBlockingReaderTextView(usingTextLayoutManager: false)" in page_vc_code

    host_code = (GLASSREAD / "Reader" / "PageTurnContainerView.swift").read_text(encoding="utf-8")
    for marker in [
        "class LeftEdgeYieldingContainerView",
        "shouldYieldTouchToNavigationEdgeBack(",
        "coordinateWithNavigationEdgePop()",
        "struct ReaderNavigationEdgePopEnabler",
        "class ReaderNavigationEdgePopController",
    ]:
        assert marker in host_code, f"Missing edge-pop / left-edge yield marker: {marker}"

    shelf_code = (GLASSREAD / "UI" / "BookshelfView.swift").read_text(encoding="utf-8")
    assert ".navigationDestination(item: $readerLaunch)" in shelf_code
    assert ".navigationTransition(.zoom(" in shelf_code
    assert ".matchedTransitionSource(" in shelf_code
    assert ".fullScreenCover(item: $readingBook)" not in shelf_code

    detail_code = (GLASSREAD / "UI" / "BookDetailView.swift").read_text(encoding="utf-8")
    assert ".navigationDestination(isPresented: $showReader)" in detail_code
    assert ".navigationTransition(.zoom(" in detail_code
    assert ".matchedTransitionSource(" in detail_code
    assert ".fullScreenCover(isPresented: $showReader)" not in detail_code

    reader_code = (GLASSREAD / "Reader" / "ReaderView.swift").read_text(encoding="utf-8")
    assert "ReaderNavigationEdgePopEnabler(" in reader_code

    dhl_code = (GLASSREAD / "Network" / "DahuilangClient.swift").read_text(encoding="utf-8")
    assert "friendlyUpstreamErrorMessage(" in dhl_code
    assert "isTransientUpstreamErrorMessage(" in dhl_code

    discover_code = (GLASSREAD / "UI" / "FanqieDiscoverView.swift").read_text(encoding="utf-8")
    assert "fallbackStoreQuickSwitchRow" in discover_code

    swift_tests = (ROOT / "GlassReadTests" / "GlassReadCoreTests.swift").read_text(encoding="utf-8")
    assert "testPaginationClearsFirstLineIndentOnCrossPageContinuationAndBindsCommentBadges" in swift_tests
    assert "testReaderHostYieldsLeftEdgeTouchesForInteractiveSwipeBackAndRoutesLaunchTokensUniquely" in swift_tests
    assert "testUpstreamErrorTranslatorReplacesRawGoEOFAndPrioritizesHealthyBookstores" in swift_tests


def test_comprehensive_reader_tts_shelf_discover_and_cache_optimizations():
    settings_code = (GLASSREAD / "Models" / "ReaderSettings.swift").read_text(encoding="utf-8")
    for marker in [
        "struct ReaderPaginationSignature",
        "var paginationSignature: ReaderPaginationSignature",
        "var paperTextureEnabled: Bool",
        "var autoTurnIntervalSeconds: Double",
        "var autoScrollPointsPerSecond: Double",
    ]:
        assert marker in settings_code, f"Missing ReaderSettings optimization marker: {marker}"

    pagination_code = (GLASSREAD / "Reader" / "TextPaginationEngine.swift").read_text(encoding="utf-8")
    assert "func paginateAsync(" in pagination_code
    assert "func buildChapterAttributedTextWithRanges(" in pagination_code
    assert "var bookProgressPercent: Double" in pagination_code

    page_vc_code = (GLASSREAD / "Reader" / "ReaderPageViewController.swift").read_text(encoding="utf-8")
    for marker in [
        "enum ReaderPaperTextureProvider",
        "func applyVisualState(",
        "func resolveSentenceRange(",
        "batteryLevelDidChangeNotification",
        "onLongPressSelection",
    ]:
        assert marker in page_vc_code, f"Missing ReaderPageViewController marker: {marker}"

    host_code = (GLASSREAD / "Reader" / "PageTurnContainerView.swift").read_text(encoding="utf-8")
    for marker in [
        "programmaticTurnToken",
        "func stepPageAnimated(",
        "func adaptiveCoverDuration(",
        "applyVisualStateToVisiblePages()",
    ]:
        assert marker in host_code, f"Missing PageTurnContainerView marker: {marker}"

    reader_code = (GLASSREAD / "Reader" / "ReaderView.swift").read_text(encoding="utf-8")
    for marker in [
        "oldVal.paginationSignature != newVal.paginationSignature",
        "selectionActionOverlay(",
        "autoReadFloatingBar",
        "syncTTSHighlightAndPage(",
        "ReaderSourceProbeResult",
        "purifiedScrollCache",
    ]:
        assert marker in reader_code, f"Missing ReaderView optimization marker: {marker}"

    sheets_code = (GLASSREAD / "Reader" / "ReaderMenuSheets.swift").read_text(encoding="utf-8")
    assert "fullTextSearchTabBody" in sheets_code
    assert "highlightsTabBody" in sheets_code

    tts_code = (GLASSREAD / "Services" / "TTSService.swift").read_text(encoding="utf-8")
    for marker in [
        "activeUtteranceId",
        "activeAudioPlayerId",
        "handleSettingsChanged(",
        "MPMediaItemPropertyArtwork",
        "var activeBook: BookItem?",
    ]:
        assert marker in tts_code, f"Missing TTSService optimization marker: {marker}"

    shelf_store = (GLASSREAD / "Models" / "BookshelfStore.swift").read_text(encoding="utf-8")
    for marker in [
        "scheduleDebouncedPersist()",
        "func flushPendingPersistence()",
        "func updateCatalogMeta(",
        "func recordReadingDuration(",
        "func mostRecentlyReadEntry()",
        "func groupCounts()",
    ]:
        assert marker in shelf_store, f"Missing BookshelfStore optimization marker: {marker}"

    cover_code = (GLASSREAD / "Services" / "CoverImageCache.swift").read_text(encoding="utf-8")
    assert "import ImageIO" in cover_code
    assert "func downsampleImage(" in cover_code
    assert "failedCooldowns" in cover_code

    offline_code = (GLASSREAD / "Services" / "OfflineCacheService.swift").read_text(encoding="utf-8")
    assert "func searchCachedChapters(" in offline_code
    assert "func resumePendingRecord(" in offline_code
    assert "maxConcurrentChapters = 3" in offline_code

    webdav_code = (GLASSREAD / "Services" / "BackupWebDAVService.swift").read_text(encoding="utf-8")
    assert "addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)" in webdav_code
    assert "func performAutoBackupIfDue(" in webdav_code
    assert "public var bookmarks: [ReaderBookmark]?" in webdav_code

    discover_code = (GLASSREAD / "UI" / "FanqieDiscoverView.swift").read_text(encoding="utf-8")
    assert "activeLoadTask" in discover_code
    assert "discoverCacheTTL" in discover_code
    assert "hasMore" in discover_code

    swift_tests = (ROOT / "GlassReadTests" / "GlassReadCoreTests.swift").read_text(encoding="utf-8")
    for name in [
        "testPaginationSignatureIgnoresAppearanceAndBrightnessChangesAndAsyncPaginateComputesBookProgress",
        "testReaderHighlightStoreSentenceSelectionAndFullTextSearchInOfflineCache",
        "testBookshelfUpdateBadgeReadingDurationMostRecentlyReadAndWebDAVV2Backup",
        "testChapterLocatorExtractsChapterNumberAdaptiveCoverDurationAndWordEstimate",
    ]:
        assert name in swift_tests, f"Missing Swift XCTest: {name}"










