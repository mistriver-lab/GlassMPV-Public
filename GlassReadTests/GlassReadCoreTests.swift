import XCTest
@testable import GlassRead

final class GlassReadCoreTests: XCTestCase {
    func testContentHTMLParserExtractsParagraphsCommentsAndGodNotes() {
        let html = """
        <p>第一段正文内容&#34;你好&#34;<comment ident="/get_para_review?book_id=&amp;para=1" count="42" /></p>
        <p><note ident="/get_para_review?book_id=&amp;para=1" text="这条神评太绝了&amp;笑死" /></p>
        <p>第二段普通正文</p>
        """
        let payload = ContentHTMLParser.parse(
            rawHTML: html,
            bookId: "7123456",
            itemId: "998877",
            title: "第一章 初遇",
            source: "番茄",
            tab: "小说",
            baseHost: "https://v5.langge.uk",
            fanqieSessionId: "abc123",
            includeChapterReview: true
        )

        XCTAssertEqual(payload.paragraphs.count, 3)
        XCTAssertEqual(payload.paragraphs[0].text, "第一段正文内容\"你好\"")
        XCTAssertEqual(payload.paragraphs[0].commentCount, 42)
        XCTAssertTrue(payload.paragraphs[0].commentUrl?.contains("https://v5.langge.uk/get_para_review?book_id=7123456&ssionid=abc123") == true)
        XCTAssertEqual(payload.paragraphs[1].godNoteText, "这条神评太绝了&笑死")
        XCTAssertEqual(payload.paragraphs[2].text, "第二段普通正文")
        XCTAssertTrue(payload.chapterReviewUrl?.contains("/fanqie_comment?mode=chapter") == true)
    }

    func testFanqieFilterSelectedItemsQuery() {
        let filter = FanqieFilterState(wordFilter: "100万字以上", statusFilter: "完结", sortFilter: "评分")
        XCTAssertTrue(filter.isActive)
        XCTAssertEqual(filter.selectedItemsQueryValue, "word_num_gte100,creation_status_end,sort_score")
    }

    func testFanqieSessionSanitizeAndDeepLinks() {
        XCTAssertEqual(FanqieSyncService.sanitizeSessionId("foo=1; sessionid=xyz789; path=/"), "xyz789")
        XCTAssertEqual(FanqieSyncService.sanitizeSessionId("  rawtoken  "), "rawtoken")
        XCTAssertEqual(
            FanqieSyncService.extractCsrfToken(from: "sessionid=abc; passport_csrf_token=csrf_9988; ttwid=t1"),
            "csrf_9988"
        )
        let headers = FanqieSyncService.buildWebWriteHeaders(
            cookie: "sessionid=abc; passport_csrf_token=csrf_9988",
            referer: "https://fanqienovel.com/reader/123"
        )
        XCTAssertEqual(headers["x-secsdk-csrf-token"], "csrf_9988")
        XCTAssertEqual(headers["Origin"], "https://fanqienovel.com")

        let urls = FanqieSyncService.fanqieDeepLinkURLs(bookId: "12345", itemId: "67890")
        XCTAssertTrue(urls.contains(where: { $0.absoluteString.contains("dragon1967://reader") }))
        XCTAssertTrue(urls.contains(where: { $0.absoluteString == "https://fanqienovel.com/reader/67890" }))
    }

    func testAccountStateDecodesLegacyPayloadWithoutFullCookie() throws {
        let legacyJSON = """
        {
            "currentHost": "https://v5.langge.uk",
            "customHost": "",
            "qtToken": "tok_1",
            "qtEmail": "a@b.com",
            "qtNickname": "nick",
            "qtVipSummary": "VIP",
            "deviceId": "dev1234567890123",
            "fanqieSessionId": "sid_legacy_01",
            "fanqieUserName": "番茄用户",
            "autoSyncDahuilangShelf": true,
            "experimentalFanqieWriteBack": true,
            "preferredSource": "番茄"
        }
        """
        let decoded = try JSONDecoder().decode(AccountState.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.fanqieSessionId, "sid_legacy_01")
        XCTAssertEqual(decoded.fanqieFullCookie, "")
        XCTAssertEqual(decoded.effectiveFanqieCookie, "sessionid=sid_legacy_01")
    }

    @MainActor
    func testTextPaginationEnginePaginatesAndPreservesOffset() {
        let longParagraphs = (0..<40).map { idx in
            ParagraphBlock(
                id: idx,
                text: "这是第\(idx + 1)段用于测试微信读书风格精确分页引擎的示例中文段落，确保在不同字号和行距下能够稳定切分页面并保持字符偏移不丢失。"
            )
        }
        let payload = ChapterContentPayload(
            bookId: "1001",
            itemId: "2001",
            title: "测试长章节",
            paragraphs: longParagraphs,
            chapterReviewUrl: "https://v5.langge.uk/fanqie_comment?mode=chapter"
        )
        var settings = ReaderSettings()
        settings.fontSize = 19
        let viewport = CGSize(width: 390, height: 844)

        let pages = TextPaginationEngine.paginate(
            payload: payload,
            chapterIndex: 0,
            viewportSize: viewport,
            settings: settings
        )
        XCTAssertGreaterThan(pages.count, 1)
        XCTAssertTrue(pages.last?.isLastPageOfChapter == true)

        let midOffset = pages[1].charLocation + 5
        settings.fontSize = 23
        let largerPages = TextPaginationEngine.paginate(
            payload: payload,
            chapterIndex: 0,
            viewportSize: viewport,
            settings: settings
        )
        XCTAssertGreaterThanOrEqual(largerPages.count, pages.count)
        let mappedPage = TextPaginationEngine.pageIndex(forCharOffset: midOffset, in: largerPages)
        XCTAssertGreaterThanOrEqual(mappedPage, 1)
    }

    @MainActor
    func testBookshelfMergePreservesLocalProgress() {
        let store = BookshelfStore()
        let book = BookItem(bookId: "fq_test_999", name: "测试书", author: "作者", source: "番茄")
        store.updateProgress(
            book: book,
            chapterIndex: 12,
            chapterItemId: "item_12",
            chapterTitle: "第13章",
            charOffset: 320,
            totalChapters: 100
        )

        store.mergeFanqieSync(
            books: [book],
            groups: [BookshelfGroup(name: "玄幻精选", bookIds: ["fq_test_999"])]
        )

        let entry = store.entry(for: book)
        XCTAssertEqual(entry?.chapterIndex, 12)
        XCTAssertEqual(entry?.charOffset, 320)
        XCTAssertEqual(entry?.groupName, "玄幻精选")
        XCTAssertEqual(entry?.isFromFanqie, true)

        store.removeBook(book)
    }

    func testParseCloudProgressExtractsDahuilangAndFanqieFields() {
        let rawList: [[String: Any]] = [
            [
                "book_id": "7001",
                "book_name": "云端进度测试书",
                "author": "测试作者",
                "source": "番茄",
                "last_chapter_item_id": "latest_item_500",
                "last_chapter_title": "第500章 全书最新更新",
                "read_item_id": "item_88",
                "read_chapter_title": "第88章 决战",
                "chapter_index": 87,
                "char_offset": 412,
                "total_chapters": 500,
                "last_read_time": 1_760_000_000
            ]
        ]
        let records = DahuilangClient.parseSyncedBookArray(
            rawList,
            defaultSource: "番茄",
            defaultTab: "小说",
            origin: "dahuilang"
        )
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].progress?.chapterItemId, "item_88")
        XCTAssertEqual(records[0].progress?.chapterTitle, "第88章 决战")
        XCTAssertEqual(records[0].progress?.chapterIndex, 87)
        XCTAssertEqual(records[0].progress?.charOffset, 412)
        XCTAssertEqual(records[0].progress?.totalChapters, 500)
        XCTAssertNotNil(records[0].progress?.updatedAt)
    }

    @MainActor
    func testMergeCloudRecordsAdoptsNewerProgressAndSwitchSourcePreservesState() {
        let store = BookshelfStore()
        let book = BookItem(bookId: "cloud_sync_01", name: "同步测试", author: "作者A", source: "番茄")
        store.addOrUpdateBook(book, groupName: "追更")
        store.togglePin(book)

        let cloudProgress = CloudReadingProgress(
            bookId: "cloud_sync_01",
            source: "番茄",
            chapterIndex: 25,
            chapterItemId: "item_25",
            chapterTitle: "第26章 突破",
            charOffset: 150,
            totalChapters: 200,
            updatedAt: Date().addingTimeInterval(60),
            origin: "dahuilang"
        )
        let updated = store.mergeCloudRecords([SyncedBookRecord(book: book, progress: cloudProgress)])
        XCTAssertEqual(updated, 1)
        let syncedEntry = store.entry(for: book)
        XCTAssertEqual(syncedEntry?.chapterIndex, 25)
        XCTAssertEqual(syncedEntry?.chapterItemId, "item_25")
        XCTAssertEqual(syncedEntry?.chapterTitle, "第26章 突破")

        let altBook = BookItem(bookId: "qimao_99", name: "同步测试", author: "作者A", source: "七猫")
        store.switchBookSource(
            from: book,
            to: altBook,
            chapterIndex: 26,
            chapterItemId: "qm_26",
            chapterTitle: "第26章 突破",
            totalChapters: 210
        )
        XCTAssertNil(store.entry(for: book))
        let switched = store.entry(for: altBook)
        XCTAssertEqual(switched?.isPinned, true)
        XCTAssertEqual(switched?.groupName, "追更")
        XCTAssertEqual(switched?.chapterItemId, "qm_26")

        store.removeBook(altBook)
    }

    func testChapterLocatorResolvesByItemIdThenTitleThenIndexSkippingVolumes() {
        let chapters = [
            ChapterItem(index: 0, itemId: "v1", title: "第一卷 启程", source: "卷"),
            ChapterItem(index: 1, itemId: "c1", title: "第1章 初入江湖", source: "番茄"),
            ChapterItem(index: 2, itemId: "c2", title: "第2章 奇遇", source: "番茄"),
            ChapterItem(index: 3, itemId: "c3", title: "第3章 试炼", source: "番茄")
        ]
        XCTAssertEqual(
            ChapterLocator.resolveInitialChapterIndex(chapters: chapters, savedItemId: "c3", savedTitle: "", savedIndex: 0),
            3
        )
        XCTAssertEqual(
            ChapterLocator.resolveInitialChapterIndex(chapters: chapters, savedItemId: "", savedTitle: "第2章　奇遇", savedIndex: 0),
            2
        )
        XCTAssertEqual(
            ChapterLocator.resolveInitialChapterIndex(chapters: chapters, savedItemId: "", savedTitle: "", savedIndex: 0),
            1
        )
    }

    func testLegadoBookSourceParserDeduplicatesAndToleratesInvalidEntries() throws {
        let json = """
        [
            {
                "bookSourceUrl": "https://demo1.example.com/",
                "bookSourceName": "示例书源1",
                "bookSourceGroup": "精选,玄幻",
                "enabled": true,
                "searchUrl": "/search?q={{key}}&p={{page}}",
                "ruleSearch": {
                    "bookList": "$.data.list",
                    "name": "$.name",
                    "author": "$.author"
                }
            },
            {
                "bookSourceUrl": "https://demo1.example.com",
                "bookSourceName": "重复域名书源"
            },
            {
                "bookSourceName": "缺URL的无效书源"
            }
        ]
        """
        let (sources, warnings) = try LegadoBookSourceParser.parse(text: json)
        XCTAssertEqual(sources.count, 1)
        XCTAssertEqual(sources[0].bookSourceUrl, "https://demo1.example.com")
        XCTAssertEqual(sources[0].groupTags, ["精选", "玄幻"])
        XCTAssertEqual(warnings.count, 1)
    }

    func testLegadoRuleEngineBuildsGetAndPostRequests() {
        let src = LegadoBookSource(
            bookSourceUrl: "https://api.example.com",
            bookSourceName: "POST示例",
            searchUrl: "/v1/search,{\"method\":\"POST\",\"body\":\"keyword={{key}}&page={{page}}\"}"
        )
        let req = LegadoRuleEngine.shared.buildSearchRequest(for: src, keyword: "遮天", page: 2)
        XCTAssertEqual(req?.httpMethod, "POST")
        XCTAssertEqual(req?.url?.absoluteString, "https://api.example.com/v1/search")
        let bodyStr = req?.httpBody.flatMap { String(data: $0, encoding: .utf8) }
        XCTAssertEqual(bodyStr, "keyword=遮天&page=2")
    }

    func testSimpleRssXMLParserExtractsRssItems() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel><title>测试资讯</title>
        <item>
            <title>开源阅读书源规范更新</title>
            <link>https://example.com/post/1</link>
            <description><![CDATA[<p>支持规则订阅与调试日志</p>]]></description>
            <pubDate>Sat, 26 Dec 2026 10:00:00 +0800</pubDate>
        </item>
        </channel></rss>
        """
        let items = SimpleRssXMLParser.parse(
            data: Data(xml.utf8),
            subscriptionId: "sub_1",
            subscriptionName: "测试源"
        )
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].title, "开源阅读书源规范更新")
        XCTAssertEqual(items[0].link, "https://example.com/post/1")
        XCTAssertEqual(items[0].summary, "支持规则订阅与调试日志")
    }

    func testReadDiagnosticsLoggerFiltersAndExports() async {
        let logger = ReadDiagnosticsLogger()
        await logger.log(.info, category: .sync, "开始同步书架")
        await logger.log(.error, category: .network, "线路超时", detail: "https://v5.langge.uk")

        let errorsOnly = await logger.recentEntries(levelFilter: .error)
        XCTAssertEqual(errorsOnly.count, 1)
        XCTAssertEqual(errorsOnly[0].category, .network)

        let counts = await logger.errorAndWarnCount()
        XCTAssertEqual(counts.errors, 1)
        XCTAssertEqual(counts.total, 2)

        let exported = await logger.exportText()
        XCTAssertTrue(exported.contains("线路超时"))
    }

    func testOfflineChapterCachePersistsLoadsAndClears() async {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlassReadCacheTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let cache = OfflineChapterCache(baseDirectory: tmpDir)
        let chapters = [
            ChapterItem(index: 0, itemId: "ch_001", title: "第一章 启程", source: "番茄"),
            ChapterItem(index: 1, itemId: "ch_002", title: "第二章 归来", source: "番茄")
        ]
        await cache.saveCatalog(chapters, source: "番茄", bookId: "book_cache_01")
        let loadedCatalog = await cache.loadCatalog(source: "番茄", bookId: "book_cache_01")
        XCTAssertEqual(loadedCatalog?.count, 2)

        let payload = ChapterContentPayload(
            bookId: "book_cache_01",
            itemId: "ch_001",
            title: "第一章 启程",
            paragraphs: [ParagraphBlock(id: 0, text: "磁盘持久化测试正文")]
        )
        await cache.saveChapter(payload, source: "番茄", bookId: "book_cache_01")

        let hasCh1 = await cache.hasChapter(source: "番茄", bookId: "book_cache_01", itemId: "ch_001")
        XCTAssertTrue(hasCh1)
        let loaded = await cache.loadChapter(source: "番茄", bookId: "book_cache_01", itemId: "ch_001")
        XCTAssertEqual(loaded?.paragraphs.first?.text, "磁盘持久化测试正文")

        let cachedIds = await cache.cachedItemIds(source: "番茄", bookId: "book_cache_01", candidates: chapters)
        XCTAssertEqual(cachedIds, Set(["ch_001"]))

        let stats = await cache.stats()
        XCTAssertEqual(stats.bookCount, 1)
        XCTAssertEqual(stats.chapterCount, 1)
        XCTAssertGreaterThan(stats.totalBytes, 0)

        await cache.clearBook(source: "番茄", bookId: "book_cache_01")
        let afterClear = await cache.stats()
        XCTAssertEqual(afterClear.chapterCount, 0)
    }

    func testHttpTTSRequestBuilderAndSpeakableSegments() {
        let getReq = HttpTTSRequestBuilder.buildRequest(
            template: "http://127.0.0.1:8080/api/5/tts?text={{speakText}}&speakSpeed={{speakSpeed}}",
            text: "你好世界",
            speed: 1.5
        )
        XCTAssertEqual(getReq?.httpMethod, "GET")
        XCTAssertTrue(getReq?.url?.absoluteString.contains("speakSpeed=15") == true)

        let postReq = HttpTTSRequestBuilder.buildRequest(
            template: "https://tts.example.com/speak,{\"method\":\"POST\",\"body\":\"{\\\"text\\\":\\\"{{speakText}}\\\",\\\"rate\\\":{{speakSpeed}}}\"}",
            text: "测试正文",
            speed: 1.2,
            headersJSON: "{\"Authorization\":\"Bearer demo\"}"
        )
        XCTAssertEqual(postReq?.httpMethod, "POST")
        XCTAssertEqual(postReq?.value(forHTTPHeaderField: "Authorization"), "Bearer demo")
        let postBody = postReq?.httpBody.flatMap { String(data: $0, encoding: .utf8) }
        XCTAssertTrue(postBody?.contains("测试正文") == true)
        XCTAssertTrue(postBody?.contains("12") == true)

        let segments = HttpTTSRequestBuilder.buildSpeakableSegments(
            chapterTitle: "第1章 开篇",
            paragraphs: [
                ParagraphBlock(id: 0, text: "   "),
                ParagraphBlock(id: 1, text: "……——"),
                ParagraphBlock(id: 2, text: "真正需要朗读的正文。")
            ],
            includeTitle: true
        )
        XCTAssertEqual(segments, ["第1章 开篇", "真正需要朗读的正文。"])
    }

    @MainActor
    func testWebDAVURLAuthAndBackupSnapshotRestore() throws {
        XCTAssertEqual(
            WebDAVClient.basicAuthHeader(username: "demo", password: "secret"),
            "Basic ZGVtbzpzZWNyZXQ="
        )
        let fileURL = WebDAVClient.normalizeFileURL(
            serverURL: "https://dav.jianguoyun.com/dav/",
            folder: "/GlassReadBackup/",
            fileName: "glassread_backup_latest.json"
        )
        XCTAssertEqual(
            fileURL?.absoluteString,
            "https://dav.jianguoyun.com/dav/GlassReadBackup/glassread_backup_latest.json"
        )

        let book = BookItem(bookId: "bk_webdav_01", name: "备份测试书", author: "作者", source: "番茄")
        let entry = BookshelfEntry(
            book: book,
            groupName: "必看",
            lastReadAt: Date().addingTimeInterval(120),
            chapterIndex: 42,
            chapterItemId: "item_42",
            chapterTitle: "第43章",
            totalChapters: 200
        )
        let snapshot = GlassReadBackupSnapshot(
            bookshelfEntries: [entry],
            bookshelfGroups: [BookshelfGroup(name: "必看", bookIds: ["bk_webdav_01"])],
            readerSettings: ReaderSettings(),
            ttsSettings: TTSSettings(),
            bookSources: [],
            subscriptions: []
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(snapshot)
        let decoded = try BackupManager.decodeSnapshot(from: encoded)
        XCTAssertEqual(decoded.bookshelfEntries.count, 1)
        XCTAssertEqual(decoded.bookshelfEntries[0].chapterIndex, 42)

        let store = BookshelfStore()
        store.restoreFromBackup(entries: decoded.bookshelfEntries, groups: decoded.bookshelfGroups, replaceExisting: false)
        XCTAssertEqual(store.entry(for: book)?.chapterIndex, 42)
        store.removeBook(book)
    }

    @MainActor
    func testSparseLastPageHeaderStaysPinnedAndReviewButtonNeverOverlapsText() {
        var settings = ReaderSettings()
        settings.fontSize = 24
        settings.showChapterReview = true

        let payload = ChapterContentPayload(
            bookId: "fq_layout_01",
            itemId: "ch_350",
            title: "第350章 偷偷把它们带走，玄微帝君不会追杀他吧",
            paragraphs: [
                ParagraphBlock(id: 0, text: "会来追杀他。", commentCount: 16, commentUrl: "https://v5.langge.uk/comment?p=1")
            ],
            chapterReviewUrl: "https://v5.langge.uk/fanqie_comment?mode=chapter"
        )
        let metrics = ReaderLayoutMetrics(
            containerSize: CGSize(width: 393, height: 852),
            safeTop: 59,
            safeBottom: 34,
            horizontalMargin: settings.horizontalMargin
        )
        let pages = TextPaginationEngine.paginate(
            payload: payload,
            chapterIndex: 349,
            metrics: metrics,
            settings: settings
        )
        guard let lastSlice = pages.last else {
            XCTFail("Expected at least one page slice")
            return
        }

        let vc = ReaderPageViewController(
            slice: lastSlice,
            settings: settings,
            onOpenCommentURL: { _ in },
            onOpenChapterReview: { _ in }
        )
        vc.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        vc.loadViewIfNeeded()
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()

        XCTAssertEqual(vc.headerLabelFrameForTesting.height, ReaderLayoutMetrics.headerHeight, accuracy: 0.5)
        XCTAssertLessThan(vc.headerLabelFrameForTesting.minY, 40)
        XCTAssertFalse(vc.isReviewButtonHiddenForTesting)
        XCTAssertFalse(vc.textViewFrameForTesting.intersects(vc.reviewButtonFrameForTesting))
        XCTAssertLessThanOrEqual(
            vc.textViewFrameForTesting.maxY,
            vc.reviewButtonFrameForTesting.minY - ReaderLayoutMetrics.reviewTopSpacing + 0.5
        )
        XCTAssertLessThanOrEqual(
            vc.reviewButtonFrameForTesting.maxY,
            vc.footerLeftFrameForTesting.minY - ReaderLayoutMetrics.reviewBottomSpacing + 0.5
        )
    }

    @MainActor
    func testPaginationReservesSpaceForChapterReviewOnLastPage() {
        var settings = ReaderSettings()
        settings.fontSize = 22
        settings.showChapterReview = true

        let paragraphs = (0..<28).map { idx in
            ParagraphBlock(
                id: idx,
                text: "第\(idx + 1)段测试正文，用于验证章末存在本章说按钮时分页器会严格预留按钮高度，防止正文末行与胶囊按钮重叠。"
            )
        }
        let payload = ChapterContentPayload(
            bookId: "fq_layout_02",
            itemId: "ch_351",
            title: "第351章 既是求学，便该尊为师尊",
            paragraphs: paragraphs,
            chapterReviewUrl: "https://v5.langge.uk/fanqie_comment?mode=chapter"
        )
        let metrics = ReaderLayoutMetrics(
            containerSize: CGSize(width: 393, height: 852),
            safeTop: 59,
            safeBottom: 34,
            horizontalMargin: settings.horizontalMargin
        )
        let pages = TextPaginationEngine.paginate(
            payload: payload,
            chapterIndex: 350,
            metrics: metrics,
            settings: settings
        )
        guard let lastPage = pages.last else {
            XCTFail("Expected paginated slices")
            return
        }
        let usedHeight = TextPaginationEngine.measureUsedHeight(
            of: lastPage.attributedText,
            width: metrics.textWidth
        )
        XCTAssertLessThanOrEqual(usedHeight, metrics.lastPageWithReviewTextHeight + 2.0)
    }

    @MainActor
    func testFontSizeChangeWithIdenticalPageCountStillRefreshesHostPage() {
        let payload = ChapterContentPayload(
            bookId: "fq_font_01",
            itemId: "ch_short",
            title: "短章字号刷新测试",
            paragraphs: [
                ParagraphBlock(id: 0, text: "这是一段在 19pt 和 24pt 下都仅占一页的短正文，用于回归验证字号修改不会被旧状态吞掉。")
            ],
            chapterReviewUrl: nil
        )
        let metrics = ReaderLayoutMetrics(
            containerSize: CGSize(width: 393, height: 852),
            safeTop: 59,
            safeBottom: 34,
            horizontalMargin: 22
        )

        var settings19 = ReaderSettings()
        settings19.fontSize = 19
        let rev1 = UUID()
        let pages19 = TextPaginationEngine.paginate(
            payload: payload,
            chapterIndex: 0,
            metrics: metrics,
            settings: settings19,
            revision: rev1
        )
        XCTAssertEqual(pages19.count, 1)

        var settings24 = settings19
        settings24.fontSize = 24
        let rev2 = UUID()
        let pages24 = TextPaginationEngine.paginate(
            payload: payload,
            chapterIndex: 0,
            metrics: metrics,
            settings: settings24,
            revision: rev2
        )
        XCTAssertEqual(pages24.count, 1)

        let host = ReaderHostViewController(settings: settings19)
        host.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        host.loadViewIfNeeded()
        host.update(pages: pages19, currentIndex: 0, paginationRevision: rev1, settings: settings19)

        // Simulate SwiftUI two-pass update race:
        // Pass 1 delivers new settings with stale pages; Pass 2 delivers repaginated pages with same page count.
        host.update(pages: pages19, currentIndex: 0, paginationRevision: rev1, settings: settings24)
        host.update(pages: pages24, currentIndex: 0, paginationRevision: rev2, settings: settings24)

        guard let activeVC = host.activePageViewControllerForTesting,
              let rendered = activeVC.renderedAttributedTextForTesting,
              rendered.length > 0 else {
            XCTFail("Expected active ReaderPageViewController with rendered text")
            return
        }
        XCTAssertEqual(activeVC.slice.paginationRevision, rev2)
        let bodyFont = rendered.attribute(.font, at: rendered.length - 1, effectiveRange: nil) as? UIFont
        XCTAssertEqual(bodyFont?.pointSize ?? 0, 24.0, accuracy: 0.1)
    }

    func testReaderSettingsFontSizeClampingAndPresets() {
        var settings = ReaderSettings()
        settings.fontSize = 12
        settings.stepFontSize(by: -5)
        XCTAssertEqual(settings.fontSize, ReaderSettings.minFontSize)

        settings.fontSize = 36
        settings.stepFontSize(by: 5)
        XCTAssertEqual(settings.fontSize, ReaderSettings.maxFontSize)

        settings.applyPreset(.large)
        XCTAssertEqual(settings.matchedPreset, .large)
        XCTAssertEqual(settings.fontSize, ReaderTypographyPreset.large.fontSize)
    }

    func testTapZoneModesResolveStandardFanqieAndLeftHandCorrectly() {
        let size = CGSize(width: 400, height: 800)

        XCTAssertEqual(ReaderTapZoneMode.standard.resolveAction(at: CGPoint(x: 40, y: 400), in: size), .previousPage)
        XCTAssertEqual(ReaderTapZoneMode.standard.resolveAction(at: CGPoint(x: 200, y: 400), in: size), .toggleHUD)
        XCTAssertEqual(ReaderTapZoneMode.standard.resolveAction(at: CGPoint(x: 360, y: 400), in: size), .nextPage)

        // Fanqie single-hand: bottom-left & bottom-right advance forward, top-left goes back, center opens HUD.
        XCTAssertEqual(ReaderTapZoneMode.fanqieSingleHand.resolveAction(at: CGPoint(x: 60, y: 650), in: size), .nextPage)
        XCTAssertEqual(ReaderTapZoneMode.fanqieSingleHand.resolveAction(at: CGPoint(x: 340, y: 650), in: size), .nextPage)
        XCTAssertEqual(ReaderTapZoneMode.fanqieSingleHand.resolveAction(at: CGPoint(x: 60, y: 120), in: size), .previousPage)
        XCTAssertEqual(ReaderTapZoneMode.fanqieSingleHand.resolveAction(at: CGPoint(x: 200, y: 400), in: size), .toggleHUD)

        // Left-hand mode: left side advances forward, right side goes back.
        XCTAssertEqual(ReaderTapZoneMode.leftHand.resolveAction(at: CGPoint(x: 60, y: 400), in: size), .nextPage)
        XCTAssertEqual(ReaderTapZoneMode.leftHand.resolveAction(at: CGPoint(x: 200, y: 400), in: size), .toggleHUD)
        XCTAssertEqual(ReaderTapZoneMode.leftHand.resolveAction(at: CGPoint(x: 340, y: 400), in: size), .previousPage)
    }

    func testReaderSettingsBackwardCompatibleDecodingAndLowLightDimming() throws {
        let legacyJSON = """
        {
            "fontSize": 21,
            "lineSpacing": 12,
            "paragraphSpacing": 16,
            "horizontalMargin": 20,
            "topMargin": 46,
            "bottomMargin": 38,
            "firstLineIndent": true,
            "theme": "eyeGreen",
            "pageTurnMode": "scroll",
            "fontStyle": "songti",
            "showParagraphComments": true,
            "showChapterReview": true
        }
        """
        var decoded = try JSONDecoder().decode(ReaderSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.fontSize, 21)
        XCTAssertEqual(decoded.theme, .eyeGreen)
        XCTAssertEqual(decoded.tapZoneMode, .standard)
        XCTAssertTrue(decoded.followSystemBrightness)
        XCTAssertTrue(decoded.keepScreenAwake)
        XCTAssertEqual(decoded.extraLowLightDimOpacity, 0)

        decoded.followSystemBrightness = false
        decoded.customBrightness = 0.08
        XCTAssertGreaterThan(decoded.extraLowLightDimOpacity, 0.2)
    }

    func testChapterWindowNavigatorSkipsVolumesAndFiltersCatalogQueries() {
        let chapters = [
            ChapterItem(index: 0, itemId: "v1", title: "第一卷 启程", source: "卷"),
            ChapterItem(index: 1, itemId: "c1", title: "第1章 拜师", source: "番茄"),
            ChapterItem(index: 2, itemId: "v2", title: "第二卷 历练", source: "卷"),
            ChapterItem(index: 3, itemId: "c2", title: "第2章 丹道初成", source: "番茄"),
            ChapterItem(index: 4, itemId: "c3", title: "第350章 玄微帝君", source: "番茄")
        ]
        XCTAssertEqual(ReaderChapterWindowNavigator.nextReadableIndex(after: 1, in: chapters), 3)
        XCTAssertEqual(ReaderChapterWindowNavigator.previousReadableIndex(before: 3, in: chapters), 1)
        XCTAssertNil(ReaderChapterWindowNavigator.previousReadableIndex(before: 1, in: chapters))
        XCTAssertNil(ReaderChapterWindowNavigator.nextReadableIndex(after: 4, in: chapters))

        let byKeyword = ReaderChapterWindowNavigator.filterChapters(chapters, query: "玄微")
        XCTAssertEqual(byKeyword.map(\.itemId), ["c3"])
        let byNumber = ReaderChapterWindowNavigator.filterChapters(chapters, query: "350")
        XCTAssertEqual(byNumber.map(\.itemId), ["c3"])
    }

    @MainActor
    func testPageTurnHostSeamlessAdjacentChapterDataSourceDoesNotSpeculativelyJump() {
        let metrics = ReaderLayoutMetrics(
            containerSize: CGSize(width: 393, height: 852),
            safeTop: 59,
            safeBottom: 34,
            horizontalMargin: 22
        )
        var settings = ReaderSettings()
        settings.pageTurnMode = .slide

        let curSlice = TextPaginationEngine.paginate(
            payload: ChapterContentPayload(bookId: "b", itemId: "c2", title: "第2章", paragraphs: [ParagraphBlock(id: 0, text: "第二章短正文")]),
            chapterIndex: 1,
            metrics: metrics,
            settings: settings
        )
        let prevSlice = TextPaginationEngine.paginate(
            payload: ChapterContentPayload(bookId: "b", itemId: "c1", title: "第1章", paragraphs: [ParagraphBlock(id: 0, text: "第一章短正文")]),
            chapterIndex: 0,
            metrics: metrics,
            settings: settings
        ).last
        let nextSlice = TextPaginationEngine.paginate(
            payload: ChapterContentPayload(bookId: "b", itemId: "c3", title: "第3章", paragraphs: [ParagraphBlock(id: 0, text: "第三章短正文")]),
            chapterIndex: 2,
            metrics: metrics,
            settings: settings
        ).first

        let host = ReaderHostViewController(settings: settings)
        var speculativeNextCalls = 0
        var speculativePrevCalls = 0
        host.onRequestNextChapter = { speculativeNextCalls += 1 }
        host.onRequestPrevChapter = { speculativePrevCalls += 1 }
        host.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        host.loadViewIfNeeded()
        host.update(
            pages: curSlice,
            currentIndex: 0,
            paginationRevision: curSlice[0].paginationRevision,
            prevChapterLastPage: prevSlice,
            nextChapterFirstPage: nextSlice,
            settings: settings
        )

        guard let activeVC = host.activePageViewControllerForTesting,
              let pvc = host.children.first as? UIPageViewController else {
            XCTFail("Expected active UIPageViewController")
            return
        }

        let afterVC = host.pageViewController(pvc, viewControllerAfter: activeVC) as? ReaderPageViewController
        let beforeVC = host.pageViewController(pvc, viewControllerBefore: activeVC) as? ReaderPageViewController
        XCTAssertEqual(afterVC?.slice.chapterIndex, 2)
        XCTAssertEqual(beforeVC?.slice.chapterIndex, 0)
        XCTAssertEqual(speculativeNextCalls, 0)
        XCTAssertEqual(speculativePrevCalls, 0)
    }

    func testDirtyChapterValidatorBlocksEmptyAndPlaceholderContent() {
        let emptyPayload = ChapterContentPayload(bookId: "b", itemId: "1", title: "空章", paragraphs: [])
        XCTAssertFalse(ChapterContentValidator.isCacheable(emptyPayload))

        let dirtyPayload = ChapterContentPayload(
            bookId: "b",
            itemId: "2",
            title: "防盗章",
            paragraphs: [ParagraphBlock(id: 0, text: "章节内容获取失败，请先登录后阅读")]
        )
        XCTAssertFalse(ChapterContentValidator.isCacheable(dirtyPayload))

        let validPayload = ChapterContentPayload(
            bookId: "b",
            itemId: "3",
            title: "正文",
            paragraphs: [ParagraphBlock(id: 0, text: "玄微帝君负手立于山巅，远眺合虚宗云海翻涌。")]
        )
        XCTAssertTrue(ChapterContentValidator.isCacheable(validPayload))
    }

    func testThreeTierCacheSeparatesTemporaryAndPermanentAndSupportsForceInvalidate() async {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlassReadTierTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let cache = OfflineChapterCache(baseDirectory: tmpRoot)
        let tempCh = ChapterContentPayload(
            bookId: "bk_tier",
            itemId: "ch_temp",
            title: "临时章",
            paragraphs: [ParagraphBlock(id: 0, text: "这是一段保存在 L2 临时缓存中的正文内容。")]
        )
        let permCh = ChapterContentPayload(
            bookId: "bk_tier",
            itemId: "ch_perm",
            title: "永久章",
            paragraphs: [ParagraphBlock(id: 0, text: "这是一段保存在 L3 永久离线书库中的正文内容。")]
        )
        let dirtyCh = ChapterContentPayload(
            bookId: "bk_tier",
            itemId: "ch_dirty",
            title: "脏章",
            paragraphs: [ParagraphBlock(id: 0, text: "正在手打中，请稍候")]
        )

        let savedTemp = await cache.saveChapter(tempCh, source: "番茄", bookId: "bk_tier", tier: .ephemeral)
        let savedPerm = await cache.saveChapter(permCh, source: "番茄", bookId: "bk_tier", tier: .permanent)
        let savedDirty = await cache.saveChapter(dirtyCh, source: "番茄", bookId: "bk_tier", tier: .ephemeral)

        XCTAssertTrue(savedTemp)
        XCTAssertTrue(savedPerm)
        XCTAssertFalse(savedDirty)

        let beforeStats = await cache.stats(includeCoverCache: false)
        XCTAssertGreaterThan(beforeStats.temporaryBytes, 0)
        XCTAssertGreaterThan(beforeStats.permanentBytes, 0)

        await cache.clearTemporaryCache()
        let tempStillThere = await cache.hasChapter(source: "番茄", bookId: "bk_tier", itemId: "ch_temp")
        let permStillThere = await cache.hasChapter(source: "番茄", bookId: "bk_tier", itemId: "ch_perm", permanentOnly: true)
        XCTAssertFalse(tempStillThere)
        XCTAssertTrue(permStillThere)

        await cache.invalidateChapter(source: "番茄", bookId: "bk_tier", itemId: "ch_perm")
        let afterInvalidate = await cache.hasChapter(source: "番茄", bookId: "bk_tier", itemId: "ch_perm")
        XCTAssertFalse(afterInvalidate)
    }

    func testChapterFetchCoordinatorSingleFlightDeduplicatesConcurrentRequests() async throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlassReadSFTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let cache = OfflineChapterCache(baseDirectory: tmpRoot)
        let coordinator = ChapterFetchCoordinator()
        let chapter = ChapterItem(index: 0, itemId: "sf_01", title: "并发展示章", source: "番茄")
        let account = AccountState()

        actor FetchCounter {
            var count = 0
            func increment() { count += 1 }
            func value() -> Int { count }
        }
        let counter = FetchCounter()

        let fetchBlock: @Sendable () async throws -> (ChapterContentPayload, String?) = {
            await counter.increment()
            try await Task.sleep(for: .milliseconds(80))
            return (
                ChapterContentPayload(
                    bookId: "sf_book",
                    itemId: "sf_01",
                    title: "并发展示章",
                    paragraphs: [ParagraphBlock(id: 0, text: "Single-Flight 并发合并后的真实正文内容。")]
                ),
                nil
            )
        }

        async let r1 = coordinator.fetchChapter(
            bookSource: "番茄",
            bookId: "sf_book",
            chapter: chapter,
            account: account,
            enableReview: false,
            includeChapterReview: false,
            tier: .ephemeral,
            cache: cache,
            fetcher: fetchBlock
        )
        async let r2 = coordinator.fetchChapter(
            bookSource: "番茄",
            bookId: "sf_book",
            chapter: chapter,
            account: account,
            enableReview: false,
            includeChapterReview: false,
            tier: .ephemeral,
            cache: cache,
            fetcher: fetchBlock
        )

        let (res1, res2) = try await (r1, r2)
        XCTAssertEqual(res1.payload.paragraphs.first?.text, res2.payload.paragraphs.first?.text)
        let callCount = await counter.value()
        XCTAssertEqual(callCount, 1)

        // Third call hits L1/L2 cache directly without hitting network.
        let res3 = try await coordinator.fetchChapter(
            bookSource: "番茄",
            bookId: "sf_book",
            chapter: chapter,
            account: account,
            enableReview: false,
            includeChapterReview: false,
            tier: .ephemeral,
            cache: cache,
            fetcher: fetchBlock
        )
        XCTAssertTrue(res3.fromCache)
        let finalCount = await counter.value()
        XCTAssertEqual(finalCount, 1)
    }

    func testCoverImageCacheStoresReadsAndClearsDiskEntries() async {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GlassReadCoverTest_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let coverCache = CoverImageCache(diskDirectory: tmpDir, maxDiskBytes: 20 * 1024 * 1024)
        let urlStr = "https://example.com/cover_test_01.jpg"
        let key = CoverImageCache.cacheKey(for: urlStr)
        let sampleData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])

        await coverCache.storeDiskData(sampleData, forKey: key)
        let loaded = await coverCache.loadImageData(for: urlStr)
        XCTAssertEqual(loaded, sampleData)

        let stats = await coverCache.stats()
        XCTAssertEqual(stats.imageCount, 1)
        XCTAssertEqual(stats.totalBytes, Int64(sampleData.count))

        await coverCache.clearAll()
        let after = await coverCache.stats()
        XCTAssertEqual(after.imageCount, 0)
    }

    func testFontStyleCandidatesIncludeGuaranteedIOSBuiltInCJKFonts() {
        XCTAssertTrue(ReaderFontStyle.songti.candidatePostScriptNames().contains("HiraMinProN-W3"))
        XCTAssertEqual(ReaderFontStyle.songti.downloadablePostScriptName, "STSongti-SC-Regular")
        XCTAssertEqual(ReaderFontStyle.kaiti.downloadablePostScriptName, "STKaitiSC-Regular")
        XCTAssertTrue(ReaderFontStyle.hiragino.candidatePostScriptNames().contains("HiraginoSans-W3"))
        XCTAssertTrue(ReaderFontStyle.pingfangLight.candidatePostScriptNames().contains("PingFangSC-Light"))
    }

    @MainActor
    func testPageTurnHostDisablesBuiltInPageViewControllerTapInCurlAndSlideModes() {
        let metrics = ReaderLayoutMetrics(
            containerSize: CGSize(width: 393, height: 852),
            safeTop: 59,
            safeBottom: 34,
            horizontalMargin: 22
        )
        let payload = ChapterContentPayload(
            bookId: "b_anim",
            itemId: "c1",
            title: "翻书动画测试",
            paragraphs: [ParagraphBlock(id: 0, text: "用于验证仿真与平移模式下内置 Tap 手势已被禁用。")]
        )

        for mode in [PageTurnMode.curl, PageTurnMode.slide] {
            var settings = ReaderSettings()
            settings.pageTurnMode = mode
            let pages = TextPaginationEngine.paginate(
                payload: payload,
                chapterIndex: 0,
                metrics: metrics,
                settings: settings
            )
            let host = ReaderHostViewController(settings: settings)
            host.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            host.loadViewIfNeeded()
            host.update(pages: pages, currentIndex: 0, paginationRevision: pages[0].paginationRevision, settings: settings)
            XCTAssertTrue(host.isBuiltInPageViewTapDisabledForTesting, "Built-in UIPageViewController tap should be disabled in \(mode)")
        }
    }

    @MainActor
    func testCloudProgressMergeAdoptsRemoteTitleProgressWhenLocalOnlyAtChapterZero() {
        let store = BookshelfStore()
        let book = BookItem(bookId: "sync_fix_01", name: "同步修复测试", author: "作者", source: "番茄")
        // Simulate user having just opened chapter 1 locally (index 0, charOffset 0, recent lastReadAt).
        store.updateProgress(
            book: book,
            chapterIndex: 0,
            chapterItemId: "item_ch1",
            chapterTitle: "第1章 开篇",
            charOffset: 0,
            totalChapters: 300
        )

        // Cloud returns progress without numeric chapterIndex or updatedAt, only itemId + Chinese title.
        let remoteProgress = CloudReadingProgress(
            bookId: "sync_fix_01",
            source: "番茄",
            chapterIndex: nil,
            chapterItemId: "item_ch128",
            chapterTitle: "第128章 破境",
            charOffset: 0,
            totalChapters: 300,
            updatedAt: nil,
            origin: "fanqie_history"
        )
        XCTAssertEqual(BookshelfStore.inferredChapterIndex(fromTitle: "第128章 破境"), 127)

        let updated = store.mergeCloudRecords([SyncedBookRecord(book: book, progress: remoteProgress)])
        XCTAssertEqual(updated, 1)
        let entry = store.entry(for: book)
        XCTAssertEqual(entry?.chapterIndex, 127)
        XCTAssertEqual(entry?.chapterItemId, "item_ch128")
        XCTAssertEqual(entry?.chapterTitle, "第128章 破境")
        store.removeBook(book)
    }

    func testCloudResponseSuccessHelpersAcceptFlexibleCodes() {
        XCTAssertTrue(DahuilangClient.isDahuilangSuccessResponse(["code": 0]))
        XCTAssertTrue(DahuilangClient.isDahuilangSuccessResponse(["code": 200]))
        XCTAssertTrue(DahuilangClient.isDahuilangSuccessResponse(["msg": "更新成功"]))
        XCTAssertFalse(DahuilangClient.isDahuilangSuccessResponse(["code": 500, "msg": "失败"]))

        XCTAssertTrue(FanqieSyncService.isFanqieSuccessResponse(httpStatus: 200, json: ["code": 0]))
        XCTAssertTrue(FanqieSyncService.isFanqieSuccessResponse(httpStatus: 200, json: ["code": "0"]))
        XCTAssertFalse(FanqieSyncService.isFanqieSuccessResponse(httpStatus: 401, json: ["code": 0]))
    }

    func testDahuilangEncodeQueryValueEscapesReservedCharacters() {
        let encoded = DahuilangClient.encodeQueryValue("C++ & 1=2? #1")
        XCTAssertFalse(encoded.contains("+"))
        XCTAssertFalse(encoded.contains("&"))
        XCTAssertFalse(encoded.contains("="))
        XCTAssertFalse(encoded.contains("?"))
        XCTAssertFalse(encoded.contains("#"))
    }

    func testOLEDEyeCarePresetKeepsHardwareFloorAndAppliesSoftwareDimmingAndWarmFilter() {
        var settings = ReaderSettings()
        settings.applyOLEDEyeCarePreset(isDarkEnvironment: true)

        XCTAssertTrue(settings.oledAntiFlickerEnabled)
        XCTAssertEqual(settings.theme, .oledCharcoal)
        XCTAssertTrue(settings.theme.isDark)
        // Even if system brightness is 12% (harsh 480Hz PWM zone), hardware floor holds at 45%.
        let hw = settings.resolvedHardwareBrightness(currentSystemBrightness: 0.12)
        XCTAssertEqual(hw ?? 0, 0.45, accuracy: 0.001)
        XCTAssertGreaterThan(settings.extraLowLightDimOpacity, 0.3)
        XCTAssertGreaterThan(settings.warmFilterOverlayOpacity, 0.1)

        settings.followSystemAppearance = true
        settings.preferredDayTheme = .eyeGreen
        settings.preferredNightTheme = .oledCharcoal
        XCTAssertEqual(settings.resolvedTheme(for: .light), .eyeGreen)
        XCTAssertEqual(settings.resolvedTheme(for: .dark), .oledCharcoal)
    }

    func testReaderContentPurifierStripsDuplicateTitleAdsAndConvertsTraditionalChinese() {
        let payload = ChapterContentPayload(
            bookId: "p1",
            itemId: "c1",
            title: "第10章 剑道宗师",
            paragraphs: [
                ParagraphBlock(id: 0, text: "第10章 剑道宗师"),
                ParagraphBlock(id: 1, text: "天才一秒记住本站笔趣阁地址"),
                ParagraphBlock(id: 2, text: "他拔出长剑，直指苍穹。")
            ]
        )

        let purified = ReaderContentPurifier.purify(payload: payload, purifyEnabled: true, traditionalChinese: false)
        XCTAssertEqual(purified.paragraphs.count, 1)
        XCTAssertEqual(purified.paragraphs[0].text, "他拔出长剑，直指苍穹。")

        let traditional = ReaderContentPurifier.purify(payload: payload, purifyEnabled: true, traditionalChinese: true)
        XCTAssertTrue(traditional.title.contains("劍"))
        XCTAssertTrue(traditional.paragraphs[0].text.contains("長劍"))
    }

    @MainActor
    func testReaderBookmarkStoreTogglesAndPersistsBookmarks() {
        let key = "glassread.test.bookmarks.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: key) }

        let store = ReaderBookmarkStore(storageKey: key)
        let book = BookItem(bookId: "bm_book_01", name: "书签测试", author: "作者", source: "番茄")

        let added = store.toggleBookmark(
            book: book,
            chapterIndex: 5,
            chapterItemId: "item_5",
            chapterTitle: "第6章 测试",
            charOffset: 240,
            excerpt: "这是一段用于测试书签功能的正文摘录。"
        )
        XCTAssertTrue(added)
        XCTAssertEqual(store.bookmarks(for: book).count, 1)
        XCTAssertNotNil(store.matchingBookmark(for: book, chapterIndex: 5, charOffset: 260))

        // Reload from persistence
        let reloaded = ReaderBookmarkStore(storageKey: key)
        XCTAssertEqual(reloaded.bookmarks(for: book).count, 1)

        // Toggle again removes it
        let removedState = reloaded.toggleBookmark(
            book: book,
            chapterIndex: 5,
            chapterItemId: "item_5",
            chapterTitle: "第6章 测试",
            charOffset: 250,
            excerpt: ""
        )
        XCTAssertFalse(removedState)
        XCTAssertTrue(reloaded.bookmarks(for: book).isEmpty)
    }

    func testFanqieResolveNumericIdDecodesBase64AndPreservesPlainNumbers() {
        XCTAssertEqual(
            FanqieSyncService.resolveFanqieNumericId("NzY1Njk5ODIzMzM4MTU1NTIyNQ"),
            "7656998233381555225"
        )
        XCTAssertEqual(
            FanqieSyncService.resolveFanqieNumericId("NzU5ODUwMDU2MTUwNzMyMjkwNA"),
            "7598500561507322904"
        )
        XCTAssertEqual(
            FanqieSyncService.resolveFanqieNumericId("7689704686835728921"),
            "7689704686835728921"
        )
        XCTAssertEqual(
            FanqieSyncService.resolveFanqieNumericId("plain_non_numeric"),
            "plain_non_numeric"
        )

        let urls = FanqieSyncService.fanqieDeepLinkURLs(
            bookId: "NzY1Njk5ODIzMzM4MTU1NTIyNQ",
            itemId: "7689704686835728921"
        )
        XCTAssertTrue(urls.contains(where: { $0.absoluteString == "dragon1967://reader?book_id=7656998233381555225&item_id=7689704686835728921" }))
        XCTAssertTrue(urls.contains(where: { $0.absoluteString == "https://fanqienovel.com/page/7656998233381555225" }))
    }

    @MainActor
    func testParseCloudProgressIgnoresLatestChapterMetadataAndOfficialProgressCorrectsPollutedEntry() {
        // 1. 仅含 last_chapter_title / last_chapter_item_id（全书最新章）的书架或历史数据绝不能被解析为阅读进度
        let latestOnlyList: [[String: Any]] = [
            [
                "book_id": "NzY1Njk5ODIzMzM4MTU1NTIyNQ",
                "book_name": "长篇连载测试",
                "author": "作者",
                "source": "番茄",
                "last_chapter_item_id": "latest_999",
                "last_chapter_title": "第500章 全书最新章"
            ]
        ]
        let shelfRecords = DahuilangClient.parseSyncedBookArray(latestOnlyList, defaultSource: "番茄", defaultTab: "小说", origin: "fanqie_shelf")
        let histRecords = DahuilangClient.parseSyncedBookArray(latestOnlyList, defaultSource: "番茄", defaultTab: "小说", origin: "fanqie_history")
        let dhlRecords = DahuilangClient.parseSyncedBookArray(latestOnlyList, defaultSource: "番茄", defaultTab: "小说", origin: "dahuilang")
        XCTAssertNil(shelfRecords[0].progress)
        XCTAssertNil(histRecords[0].progress)
        XCTAssertNil(dhlRecords[0].progress)

        // 2. 番茄官方 bookshelf/info 返回的真实阅读进度能够正确解析
        let officialJSON = """
        {
            "code": 0,
            "data": {
                "book_shelf_info": [
                    {
                        "book_id": "7656998233381555225",
                        "item_id": "7689704686835728921",
                        "read_progress": 29,
                        "last_read_time": 1760000123
                    }
                ]
            }
        }
        """
        let officialMap = FanqieSyncService.parseOfficialBookshelfProgress(data: Data(officialJSON.utf8))
        let official = officialMap["7656998233381555225"]
        XCTAssertNotNil(official)
        XCTAssertEqual(official?.chapterItemId, "7689704686835728921")
        XCTAssertEqual(official?.chapterIndex, 29)
        XCTAssertEqual(official?.origin, "fanqie_official")

        // 3. 本地已被旧版误写为「全书最新章」(第500章) 时，收到番茄官方真实进度(第30章) 能够自动纠偏回退
        let store = BookshelfStore()
        let book = BookItem(
            bookId: "NzY1Njk5ODIzMzM4MTU1NTIyNQ",
            name: "长篇连载测试",
            author: "作者",
            source: "番茄",
            lastChapterTitle: "第500章 全书最新章"
        )
        store.updateProgress(
            book: book,
            chapterIndex: 499,
            chapterItemId: "latest_999",
            chapterTitle: "第500章 全书最新章",
            charOffset: 0,
            totalChapters: 500
        )
        let remapped = CloudReadingProgress(
            bookId: book.bookId,
            source: "番茄",
            chapterIndex: 29,
            chapterItemId: "7689704686835728921",
            chapterTitle: "",
            charOffset: 0,
            totalChapters: 500,
            updatedAt: Date().addingTimeInterval(-3600),
            origin: "fanqie_official"
        )
        let updated = store.mergeCloudRecords([SyncedBookRecord(book: book, progress: remapped)], markFromFanqie: true)
        XCTAssertEqual(updated, 1)
        let fixed = store.entry(for: book)
        XCTAssertEqual(fixed?.chapterIndex, 29)
        XCTAssertEqual(fixed?.chapterItemId, "7689704686835728921")
        XCTAssertEqual(fixed?.chapterTitle, "")
        store.removeBook(book)
    }

    func testPageTurnModeIncludesInstantNoAnimationMode() throws {
        XCTAssertTrue(PageTurnMode.allCases.contains(.none))
        XCTAssertEqual(PageTurnMode.none.displayName, "无动画")
        let encoded = try JSONEncoder().encode(PageTurnMode.none)
        let decoded = try JSONDecoder().decode(PageTurnMode.self, from: encoded)
        XCTAssertEqual(decoded, .none)
    }

    @MainActor
    func testBookshelfBatchOperationsGroupsPinDeleteAndSorting() {
        let store = BookshelfStore()
        let b1 = BookItem(bookId: "batch_1", name: "阿尔法书", author: "甲", source: "番茄")
        let b2 = BookItem(bookId: "batch_2", name: "贝塔书", author: "乙", source: "番茄")
        let b3 = BookItem(bookId: "batch_3", name: "伽马书", author: "丙", source: "七猫")
        store.addOrUpdateBook(b1)
        store.addOrUpdateBook(b2)
        store.addOrUpdateBook(b3)

        store.createCustomGroup("追更精选")
        store.moveBooks(ids: Set([b1.id, b2.id]), toGroup: "追更精选")
        XCTAssertEqual(store.sortedEntries(for: "追更精选").count, 2)

        store.setPinned(true, for: Set([b2.id]))
        let pinnedFirst = store.sortedEntries(for: "追更精选", sortOrder: .title)
        XCTAssertEqual(pinnedFirst.first?.book.bookId, "batch_2")

        let filtered = store.sortedEntries(for: "全部", searchQuery: "伽马")
        XCTAssertEqual(filtered.map(\.book.bookId), ["batch_3"])

        store.removeBooks(ids: Set([b1.id, b2.id, b3.id]))
        store.deleteCustomGroup("追更精选")
        XCTAssertNil(store.entry(for: b1))
        XCTAssertNil(store.entry(for: b2))
        XCTAssertNil(store.entry(for: b3))
    }

    @MainActor
    func testCrossEncodingBookIdDeduplicationAndForceAdoptRemoteProgress() {
        let store = BookshelfStore()
        // Base64 encoded "7656998233381555225" -> "NzY1Njk5ODIzMzM4MTU1NTIyNQ"
        let b64Book = BookItem(bookId: "NzY1Njk5ODIzMzM4MTU1NTIyNQ", name: "跨编码测试", author: "作者", source: "番茄")
        store.updateProgress(
            book: b64Book,
            chapterIndex: 5,
            chapterItemId: "old_item",
            chapterTitle: "第6章",
            charOffset: 100,
            totalChapters: 200
        )

        // Cloud returns numeric ID + group using numeric ID + older timestamp but forceAdoptRemote=true
        let numericBook = BookItem(bookId: "7656998233381555225", name: "跨编码测试", author: "作者", source: "番茄")
        let remoteProgress = CloudReadingProgress(
            bookId: "7656998233381555225",
            source: "番茄",
            chapterIndex: 88,
            chapterItemId: "7689704686835728921",
            chapterTitle: "第89章 真相",
            charOffset: 0,
            totalChapters: 200,
            updatedAt: Date().addingTimeInterval(-600),
            origin: "fanqie_official"
        )
        let updated = store.mergeCloudRecords(
            [SyncedBookRecord(book: numericBook, progress: remoteProgress)],
            groups: [BookshelfGroup(name: "玄幻", bookIds: ["7656998233381555225"])],
            markFromFanqie: true,
            forceAdoptRemote: true
        )
        XCTAssertEqual(updated, 1)
        let matched = store.entries.filter { FanqieSyncService.resolveFanqieNumericId($0.book.bookId) == "7656998233381555225" }
        XCTAssertEqual(matched.count, 1)
        XCTAssertEqual(matched.first?.chapterIndex, 88)
        XCTAssertEqual(matched.first?.groupName, "玄幻")

        store.removeBooks(ids: Set(matched.map(\.id)))
        store.deleteCustomGroup("玄幻")
    }

    func testFanqieEncodeAndDecodeBookIdRoundTrip() {
        let numeric = "7143038691944959011"
        let encoded = FanqieSyncService.encodeDahuilangFanqieBookId(numeric)
        XCTAssertEqual(encoded, "NzE0MzAzODY5MTk0NDk1OTAxMQ")
        XCTAssertEqual(FanqieSyncService.resolveFanqieNumericId(encoded), numeric)
        // Idempotent when already encoded or non-numeric
        XCTAssertEqual(FanqieSyncService.encodeDahuilangFanqieBookId(encoded), encoded)
        XCTAssertEqual(FanqieSyncService.encodeDahuilangFanqieBookId("custom_slug"), "custom_slug")
    }

    func testParseOfficialShelfMetadataProgressAndMultiDetail() {
        let shelfJSON = """
        {
            "code": 0,
            "data": {
                "group_data": [
                    { "group_id": "g1", "group_name": "追更" }
                ],
                "book_shelf_info": [
                    {
                        "book_id": "7143038691944959011",
                        "add_shelf_time": 1700000100,
                        "last_operate_time": 1760000900,
                        "modify_time": 1760000500,
                        "asterisked": true,
                        "group_id": "g1",
                        "book_type": 0
                    },
                    {
                        "book_id": "7656998233381555225",
                        "add_shelf_time": 1700000200,
                        "last_operate_time": 1760000200,
                        "modify_time": 1760000200,
                        "asterisked": false,
                        "book_type": 0
                    }
                ]
            }
        }
        """
        let (metaItems, groups) = FanqieSyncService.parseOfficialShelfMetadata(data: Data(shelfJSON.utf8))
        XCTAssertEqual(metaItems.count, 2)
        XCTAssertTrue(metaItems[0].isPinned)
        XCTAssertEqual(metaItems[0].groupName, "追更")
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].name, "追更")

        let progressJSON = """
        {
            "code": 0,
            "data": [
                {
                    "book_id": "7143038691944959011",
                    "item_id": "7173216089122439711",
                    "read_progress": 7,
                    "read_timestamp": 1760001000
                }
            ]
        }
        """
        let readerProg = FanqieSyncService.parseOfficialReaderProgress(data: Data(progressJSON.utf8))
        XCTAssertEqual(readerProg["7143038691944959011"]?.chapterItemId, "7173216089122439711")
        XCTAssertEqual(readerProg["7143038691944959011"]?.chapterIndex, 6)

        let multiDetailJSON = """
        {
            "code": 0,
            "data": {
                "detail_list": [
                    {
                        "book_id": "7143038691944959011",
                        "book_name": "大明亡国倒计时，先杀后抄再抢！",
                        "author": "测试作者",
                        "thumb_url": "https://example.com/c1.jpg",
                        "serial_count": "733",
                        "real_chapter_order": "7",
                        "order": "7",
                        "creation_status": "1"
                    }
                ]
            }
        }
        """
        let parsedDetail = FanqieSyncService.parseOfficialMultiDetailRecords(
            data: Data(multiDetailJSON.utf8),
            existingProgressMap: readerProg
        )
        let book = parsedDetail.books["7143038691944959011"]
        XCTAssertEqual(book?.bookId, "NzE0MzAzODY5MTk0NDk1OTAxMQ")
        XCTAssertEqual(book?.name, "大明亡国倒计时，先杀后抄再抢！")
        XCTAssertEqual(book?.status, "连载中")
        let enriched = parsedDetail.enrichedProgress["7143038691944959011"]
        XCTAssertEqual(enriched?.chapterIndex, 6)
        XCTAssertEqual(enriched?.totalChapters, 733)
        XCTAssertEqual(enriched?.chapterItemId, "7173216089122439711")
    }

    @MainActor
    func testBookshelfPreservesCloudOrderCalibratesStaleTimestampsAndPrunesGhostHistory() {
        let store = BookshelfStore()
        let baseTs = Date(timeIntervalSince1970: 1_760_000_000)

        // 1. 无时间戳批量合并必须严格保持正向顺序（不再倒序！）
        let noTsBooks = [
            SyncedBookRecord(book: BookItem(bookId: "7000000000000000001", name: "顺序第一本", author: "甲", source: "番茄")),
            SyncedBookRecord(book: BookItem(bookId: "7000000000000000002", name: "顺序第二本", author: "乙", source: "番茄")),
            SyncedBookRecord(book: BookItem(bookId: "7000000000000000003", name: "顺序第三本", author: "丙", source: "番茄"))
        ]
        _ = store.mergeCloudRecords(noTsBooks, markFromFanqie: true)
        let orderedNames = store.sortedEntries(for: "全部", sortOrder: .recentRead)
            .filter { $0.book.name.hasPrefix("顺序第") }
            .map(\.book.name)
        XCTAssertEqual(orderedNames, ["顺序第一本", "顺序第二本", "顺序第三本"])

        // 2. 收到番茄官方真实 lastOperateAt 时，未读旧条目的错误 Date() 自动校准回官方真实顺序
        let calibrated = [
            SyncedBookRecord(
                book: BookItem(bookId: "7000000000000000003", name: "顺序第三本", author: "丙", source: "番茄"),
                addedAt: baseTs.addingTimeInterval(-5000),
                lastOperateAt: baseTs.addingTimeInterval(300)
            ),
            SyncedBookRecord(
                book: BookItem(bookId: "7000000000000000001", name: "顺序第一本", author: "甲", source: "番茄"),
                addedAt: baseTs.addingTimeInterval(-5000),
                lastOperateAt: baseTs.addingTimeInterval(100)
            )
        ]
        _ = store.mergeCloudRecords(calibrated, markFromFanqie: true)
        // 清理掉不在官方书架集合内的幽灵历史书（7000000000000000002）
        let pruned = store.pruneRemovedFanqieShelfEntries(validNumericBookIds: Set(["7000000000000000001", "7000000000000000003"]))
        XCTAssertEqual(pruned, 1)

        let afterNames = store.sortedEntries(for: "全部", sortOrder: .recentRead)
            .filter { $0.book.name.hasPrefix("顺序第") }
            .map(\.book.name)
        XCTAssertEqual(afterNames, ["顺序第三本", "顺序第一本"])

        // 清理测试夹具
        let testIds = Set(store.entries.filter { $0.book.name.hasPrefix("顺序第") }.map(\.id))
        store.removeBooks(ids: testIds)
    }

    @MainActor
    func testDynamicFontDownloaderCoreTextCallbackDoesNotCrashMainActorIsolation() async {
        let downloader = ReaderDynamicFontDownloader.shared
        downloader.ensureFontAvailableIfNeeded(for: .songti, forceRetry: true)
        downloader.ensureFontAvailableIfNeeded(for: .kaiti, forceRetry: true)

        // Allow CoreText's background queue to invoke the progress handler and settle back to @MainActor.
        let deadline = Date().addingTimeInterval(5.0)
        while !downloader.downloadingStyles.isEmpty && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }

        // Verify all font styles still paginate and render cleanly after switching fonts.
        let metrics = ReaderLayoutMetrics(
            containerSize: CGSize(width: 393, height: 852),
            safeTop: 59,
            safeBottom: 34,
            horizontalMargin: 22
        )
        let payload = ChapterContentPayload(
            bookId: "font_switch_01",
            itemId: "ch_01",
            title: "第1章 字体切换稳定性测试",
            paragraphs: [
                ParagraphBlock(id: 0, text: "夜色如水，孤灯映卷。切换雅致宋体、书卷楷体、冬青黑体与纤细苹方均不得触发闪退。")
            ]
        )
        let host = ReaderHostViewController(settings: ReaderSettings())
        host.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        host.loadViewIfNeeded()

        for style in ReaderFontStyle.allCases {
            var settings = ReaderSettings()
            settings.fontStyle = style
            let pages = TextPaginationEngine.paginate(
                payload: payload,
                chapterIndex: 0,
                metrics: metrics,
                settings: settings
            )
            XCTAssertFalse(pages.isEmpty, "Pagination must succeed for font style \(style.rawValue)")
            host.update(
                pages: pages,
                currentIndex: 0,
                paginationRevision: pages[0].paginationRevision,
                settings: settings
            )
            XCTAssertNotNil(host.activePageViewControllerForTesting)
        }
    }

    func testReaderHUDMetricsClampingProgressAndSubtitleFormatting() {
        XCTAssertEqual(ReaderHUDMetrics.clampedChapterIndex(-5, totalChapters: 10), 0)
        XCTAssertEqual(ReaderHUDMetrics.clampedChapterIndex(4.6, totalChapters: 10), 5)
        XCTAssertEqual(ReaderHUDMetrics.clampedChapterIndex(99, totalChapters: 10), 9)
        XCTAssertEqual(ReaderHUDMetrics.clampedChapterIndex(3, totalChapters: 0), 0)

        XCTAssertEqual(ReaderHUDMetrics.progressPercent(chapterIndex: 0, totalChapters: 100), 1)
        XCTAssertEqual(ReaderHUDMetrics.progressPercent(chapterIndex: 49, totalChapters: 100), 50)
        XCTAssertEqual(ReaderHUDMetrics.progressPercent(chapterIndex: 99, totalChapters: 100), 100)
        XCTAssertEqual(ReaderHUDMetrics.progressPercent(chapterIndex: 0, totalChapters: 0), 0)

        XCTAssertEqual(
            ReaderHUDMetrics.compactSubtitle(source: "番茄", chapterTitle: "第3章 回屋", syncHint: "云端已同步"),
            "第3章 回屋 · 云端已同步"
        )
        XCTAssertEqual(
            ReaderHUDMetrics.compactSubtitle(source: "番茄", chapterTitle: "第3章 回屋", syncHint: ""),
            "第3章 回屋 · 番茄"
        )
        XCTAssertEqual(
            ReaderHUDMetrics.compactSubtitle(source: "番茄", chapterTitle: nil, syncHint: ""),
            "番茄"
        )
    }

    func testReaderInteractionStateLocksGesturesAcrossMenuAppearanceAndMoreSettings() {
        var state = ReaderInteractionState()
        XCTAssertTrue(state.allowsPageInteraction)
        XCTAssertTrue(state.allowsVolumePageTurn(settingEnabled: true, pageTurnMode: .cover, isTTSActive: false))
        XCTAssertFalse(state.showsMainMenu)
        XCTAssertFalse(state.showsAppearanceDock)
        XCTAssertFalse(state.showsStatusBar)
        XCTAssertTrue(state.hidesSystemHomeIndicator)

        // Open main menu -> underlying page & volume turn MUST be strictly locked
        state.toggleMenuFromBody()
        XCTAssertEqual(state.overlay, .menu)
        XCTAssertTrue(state.showsMainMenu)
        XCTAssertFalse(state.allowsPageInteraction)
        XCTAssertFalse(state.allowsVolumePageTurn(settingEnabled: true, pageTurnMode: .cover, isTTSActive: false))
        XCTAssertTrue(state.showsStatusBar)
        XCTAssertFalse(state.hidesSystemHomeIndicator)

        // Open appearance dock from menu -> menu closes, dock shows, page stays locked
        state.openAppearanceDock()
        XCTAssertEqual(state.overlay, .appearance)
        XCTAssertFalse(state.showsMainMenu)
        XCTAssertTrue(state.showsAppearanceDock)
        XCTAssertFalse(state.allowsPageInteraction)
        XCTAssertFalse(state.showsStatusBar)

        // Open More Settings native sheet -> dock yields cleanly to sheet, page remains locked
        state.openMoreSettingsSheet()
        XCTAssertEqual(state.activeSheet, .moreSettings)
        XCTAssertFalse(state.showsAppearanceDock)
        XCTAssertFalse(state.allowsPageInteraction)
        XCTAssertTrue(state.showsStatusBar)

        // Dismiss More Settings -> returns smoothly to appearance dock
        state.dismissSheet()
        XCTAssertNil(state.activeSheet)
        XCTAssertTrue(state.showsAppearanceDock)
        XCTAssertFalse(state.allowsPageInteraction)

        // Dismiss overlay by tapping anywhere on body -> back to immersive reading
        state.dismissOverlayToReading()
        XCTAssertEqual(state.overlay, .reading)
        XCTAssertTrue(state.allowsPageInteraction)
        XCTAssertTrue(state.hidesSystemHomeIndicator)

        // Selecting a chapter from catalog finishes straight into immersive reading
        state.toggleMenuFromBody()
        state.presentSheet(.catalog)
        XCTAssertFalse(state.allowsPageInteraction)
        state.finishNavigationToReading()
        XCTAssertEqual(state.overlay, .reading)
        XCTAssertNil(state.activeSheet)
        XCTAssertTrue(state.allowsPageInteraction)

        // Scroll mode center-zone tap guard prevents edge accidental menu popups
        let viewport = CGSize(width: 400, height: 800)
        XCTAssertTrue(ReaderInteractionState.shouldToggleMenuForScrollTap(at: CGPoint(x: 200, y: 400), in: viewport))
        XCTAssertFalse(ReaderInteractionState.shouldToggleMenuForScrollTap(at: CGPoint(x: 20, y: 400), in: viewport))
        XCTAssertFalse(ReaderInteractionState.shouldToggleMenuForScrollTap(at: CGPoint(x: 200, y: 60), in: viewport))
    }

    @MainActor
    func testPageTurnHostLocksAllTapPanAndPageViewGesturesWhenMenuIsOpen() {
        let metrics = ReaderLayoutMetrics(
            containerSize: CGSize(width: 393, height: 852),
            safeTop: 59,
            safeBottom: 34,
            horizontalMargin: 22
        )
        let payload = ChapterContentPayload(
            bookId: "lock_test_01",
            itemId: "ch_01",
            title: "第1章 菜单锁屏测试",
            paragraphs: (0..<12).map { ParagraphBlock(id: $0, text: "第\($0 + 1)段测试正文，用于验证菜单打开后底层滑动与点击翻页全部锁死。") }
        )

        for mode in [PageTurnMode.curl, .slide, .cover, .none] {
            var settings = ReaderSettings()
            settings.pageTurnMode = mode
            let pages = TextPaginationEngine.paginate(
                payload: payload,
                chapterIndex: 0,
                metrics: metrics,
                settings: settings
            )
            let host = ReaderHostViewController(settings: settings)
            host.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            host.loadViewIfNeeded()

            // Unlocked reading state
            host.update(
                pages: pages,
                currentIndex: 0,
                paginationRevision: pages[0].paginationRevision,
                settings: settings,
                isInteractionLocked: false
            )
            XCTAssertFalse(host.isInteractionLockedForTesting)
            XCTAssertTrue(host.arePageTurnGesturesEnabledForTesting, "Gestures must be active in reading state for mode \(mode.rawValue)")

            // Locked menu state -> every gesture & internal scrollView MUST be disabled
            host.update(
                pages: pages,
                currentIndex: 0,
                paginationRevision: pages[0].paginationRevision,
                settings: settings,
                isInteractionLocked: true
            )
            XCTAssertTrue(host.isInteractionLockedForTesting)
            XCTAssertFalse(host.arePageTurnGesturesEnabledForTesting, "All page-turn gestures must lock while HUD is open for mode \(mode.rawValue)")

            // Re-unlocked -> restored cleanly while keeping built-in UIPageViewController tap disabled
            host.update(
                pages: pages,
                currentIndex: 0,
                paginationRevision: pages[0].paginationRevision,
                settings: settings,
                isInteractionLocked: false
            )
            XCTAssertTrue(host.arePageTurnGesturesEnabledForTesting)
            XCTAssertTrue(host.isBuiltInPageViewTapDisabledForTesting)
        }
    }

    func testDiscoverStoreProfileSectionFilteringAndURLPathEncodingAcrossAllBookstores() {
        for src in GlassReadSourceCatalog.discoverSources {
            let profile = DiscoverStoreProfile.profile(for: src)
            XCTAssertEqual(profile.source, src)
            XCTAssertFalse(profile.channels.isEmpty)
            let fallback = profile.resolvedChannel(.recommend)
            XCTAssertTrue(profile.channels.contains(fallback))
        }

        XCTAssertEqual(DahuilangClient.cleanDiscoverSectionTitle("°・*.☆ 排行榜 ☆.*・°"), "排行榜")
        XCTAssertEqual(DahuilangClient.cleanDiscoverSectionTitle("当前为: 书旗 [小说] 频道:男频"), "")
        XCTAssertEqual(DahuilangClient.cleanDiscoverSectionTitle("--"), "")

        let shuqiCats = [
            DiscoverCategory(title: "全部", url: "https://v5.langge.uk/discovedata?type=4&rankId=40&page={{page}}&source=书旗", section: "完结榜"),
            DiscoverCategory(title: "都市", url: "https://v5.langge.uk/discovedata?type=4&rankId=1&page={{page}}&source=书旗", section: "完结榜"),
            DiscoverCategory(title: "全部", url: "https://v5.langge.uk/discovedata?type=1&rankId=40&page={{page}}&source=书旗", section: "推荐榜")
        ]
        let finishedOnly = DiscoverStoreProfile.filterCategories(shuqiCats, source: "书旗", channel: .finished)
        XCTAssertEqual(finishedOnly.count, 2)
        XCTAssertTrue(finishedOnly.allSatisfy { $0.section == "完结榜" })
        XCTAssertEqual(DiscoverStoreProfile.orderedSections(from: shuqiCats), ["完结榜", "推荐榜"])

        let encodedPath = DahuilangClient.resolvedDiscoverPath(
            categoryUrl: "https://v5.langge.uk/discovedata?categoryid=今日必读&source_type=男频&page={{page}}&source=QQ阅读&tab=小说",
            page: 2
        )
        XCTAssertTrue(encodedPath.hasPrefix("/discovedata?"))
        XCTAssertTrue(encodedPath.contains("page=2"))
        XCTAssertFalse(encodedPath.contains("今日必读"))
        XCTAssertNotNil(URL(string: "https://v5.langge.uk\(encodedPath)"))
    }

    func testBookCoverScoreBadgeFormattingHandlesNumericPopularityAndRankText() {
        XCTAssertEqual(BookCoverView.formattedScoreBadge("9.5"), "9.5分")
        XCTAssertEqual(BookCoverView.formattedScoreBadge("8.8分"), "8.8分")
        XCTAssertEqual(BookCoverView.formattedScoreBadge("55万热度"), "55万热度")
        XCTAssertEqual(BookCoverView.formattedScoreBadge("分类完本榜第3名"), "TOP3")
        XCTAssertNil(BookCoverView.formattedScoreBadge("0"))
        XCTAssertNil(BookCoverView.formattedScoreBadge("0.0"))
        XCTAssertNil(BookCoverView.formattedScoreBadge(""))
    }

    @MainActor
    func testPaginationClearsFirstLineIndentOnCrossPageContinuationAndBindsCommentBadges() {
        let longParagraph = String(repeating: "这种房子比瓦房简单，干透了以后也挺结实，关键是房顶还能晾晒谷物干菜，夏天天热了还可以去房顶睡，很受欢迎。", count: 8)
        let secondParagraph = "但水泥和石灰不太好弄，得是有条件的人家才会盖这种房子。"
        let payload = ChapterContentPayload(
            bookId: "indent_test_01",
            itemId: "ch_396",
            title: "第396章 偷枪",
            paragraphs: [
                ParagraphBlock(
                    id: 0,
                    text: longParagraph,
                    commentCount: 3,
                    commentUrl: "https://v5.langge.uk/get_para_review?book_id=1&para=1"
                ),
                ParagraphBlock(id: 1, text: secondParagraph)
            ]
        )
        var settings = ReaderSettings()
        settings.fontSize = 24
        settings.firstLineIndent = true
        settings.showParagraphComments = true

        let metrics = ReaderLayoutMetrics(
            containerSize: CGSize(width: 393, height: 640),
            safeTop: 44,
            safeBottom: 34,
            horizontalMargin: 22
        )
        let pages = TextPaginationEngine.paginate(
            payload: payload,
            chapterIndex: 0,
            metrics: metrics,
            settings: settings
        )
        XCTAssertGreaterThan(pages.count, 2, "Long paragraph at 24pt should span multiple pages")

        // Page 1 starts mid-way through paragraph 0 -> its leading fragment MUST have firstLineHeadIndent == 0.
        let continuationStyle = pages[1].attributedText.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertNotNil(continuationStyle)
        XCTAssertEqual(continuationStyle?.firstLineHeadIndent ?? -1, 0, accuracy: 0.01)

        // Meanwhile, the full chapter text uses non-breaking word-joiner + NBSP before comment badge [3]
        // and carries bodyStyle on the badge so [3] never orphans alone onto a new line.
        let fullText = TextPaginationEngine.buildChapterAttributedText(payload: payload, settings: settings)
        XCTAssertTrue(fullText.string.contains("\u{2060}\u{00A0}[3]"))
        let badgeRange = (fullText.string as NSString).range(of: "[3]")
        XCTAssertNotEqual(badgeRange.location, NSNotFound)
        let badgeStyle = fullText.attribute(.paragraphStyle, at: badgeRange.location, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertNotNil(badgeStyle)

        // A true new paragraph on a subsequent page must preserve its 2em firstLineHeadIndent
        // (search by leading prefix in case the second paragraph itself wraps across a page boundary).
        let secondParaPrefix = "但水泥和石灰"
        let secondParaPage = pages.first { $0.attributedText.string.contains(secondParaPrefix) }
        XCTAssertNotNil(secondParaPage)
        if let page = secondParaPage {
            let loc = (page.attributedText.string as NSString).range(of: secondParaPrefix).location
            XCTAssertNotEqual(loc, NSNotFound)
            let newParaStyle = page.attributedText.attribute(.paragraphStyle, at: loc, effectiveRange: nil) as? NSParagraphStyle
            XCTAssertGreaterThan(newParaStyle?.firstLineHeadIndent ?? 0, 20)
        }
    }

    @MainActor
    func testReaderHostYieldsLeftEdgeTouchesForInteractiveSwipeBackAndRoutesLaunchTokensUniquely() {
        XCTAssertTrue(ReaderHostViewController.shouldYieldTouchToNavigationEdgeBack(at: CGPoint(x: 0, y: 400)))
        XCTAssertTrue(ReaderHostViewController.shouldYieldTouchToNavigationEdgeBack(at: CGPoint(x: 22, y: 400)))
        XCTAssertFalse(ReaderHostViewController.shouldYieldTouchToNavigationEdgeBack(at: CGPoint(x: 23, y: 400)))
        XCTAssertFalse(ReaderHostViewController.shouldYieldTouchToNavigationEdgeBack(at: CGPoint(x: 180, y: 400)))

        let book = BookItem(bookId: "b_zoom_01", name: "测试书", author: "作者", source: "番茄")
        let heroRoute = ReaderLaunchRoute(book: book, sourceID: "hero::\(book.id)")
        let gridRoute = ReaderLaunchRoute(book: book, sourceID: "grid::\(book.id)")
        XCTAssertNotEqual(heroRoute.id, gridRoute.id)

        var state = ReaderInteractionState()
        XCTAssertTrue(state.allowsInteractiveEdgeDismiss)
        state.presentSheet(.catalog)
        XCTAssertFalse(state.allowsInteractiveEdgeDismiss)
        state.dismissSheet()
        XCTAssertTrue(state.allowsInteractiveEdgeDismiss)
    }

    func testUpstreamErrorTranslatorReplacesRawGoEOFAndPrioritizesHealthyBookstores() {
        let rawEOF = #"Get "https://api-bc.wtzw.com/api/v4/category/get-list?category_id=203": EOF"#
        XCTAssertTrue(DahuilangClient.isTransientUpstreamErrorMessage(rawEOF))
        let friendly = DahuilangClient.friendlyUpstreamErrorMessage(raw: rawEOF, source: "七猫")
        XCTAssertTrue(friendly.contains("七猫"))
        XCTAssertFalse(friendly.contains("api-bc.wtzw.com"))

        XCTAssertEqual(Array(GlassReadSourceCatalog.discoverSources.prefix(4)), ["番茄", "书旗", "塔读", "QQ阅读"])
        XCTAssertEqual(GlassReadSourceCatalog.healthyFallbackDiscoverSources, ["番茄", "书旗", "塔读", "QQ阅读"])
    }

    func testPaginationSignatureIgnoresAppearanceAndBrightnessChangesAndAsyncPaginateComputesBookProgress() async {
        var base = ReaderSettings()
        var visualOnly = base
        visualOnly.theme = .oledPureBlack
        visualOnly.customBrightness = 0.2
        visualOnly.oledAntiFlickerEnabled = true
        visualOnly.oledWhitePointReduction = 0.5
        visualOnly.warmColorFilterStrength = 0.25
        visualOnly.paperTextureEnabled = false
        visualOnly.tapZoneMode = .fanqieSingleHand
        visualOnly.autoTurnIntervalSeconds = 12
        XCTAssertEqual(base.paginationSignature, visualOnly.paginationSignature)

        var layoutChanged = base
        layoutChanged.fontSize = 24
        XCTAssertNotEqual(base.paginationSignature, layoutChanged.paginationSignature)

        let payload = ChapterContentPayload(
            bookId: "b_async",
            itemId: "c_async_10",
            title: "第十章 破晓",
            paragraphs: (0..<12).map { ParagraphBlock(id: $0, text: "这是用于验证后台异步分页引擎与全书总进度百分比计算的长段落内容，序号\($0)。") }
        )
        let metrics = ReaderLayoutMetrics(containerSize: CGSize(width: 393, height: 852), safeTop: 59, safeBottom: 34, horizontalMargin: 22)
        let slices = await TextPaginationEngine.paginateAsync(
            payload: payload,
            chapterIndex: 9,
            metrics: metrics,
            settings: base,
            bookTitle: "测试书名",
            totalBookChapters: 100
        )
        XCTAssertFalse(slices.isEmpty)
        XCTAssertEqual(slices[0].bookTitle, "测试书名")
        XCTAssertEqual(slices[0].totalBookChapters, 100)
        XCTAssertGreaterThan(slices[0].bookProgressPercent, 9.0)
        XCTAssertLessThanOrEqual(slices.last?.bookProgressPercent ?? 0, 10.01)

        let built = TextPaginationEngine.buildChapterAttributedTextWithRanges(payload: payload, settings: base)
        XCTAssertEqual(built.paragraphRanges.count, 12)
        XCTAssertGreaterThan(built.titleRange.length, 0)
    }

    @MainActor
    func testReaderHighlightStoreSentenceSelectionAndFullTextSearchInOfflineCache() async {
        let text = "第一句晨光微露。第二句剑气纵横三万里！第三句夜幕降临。"
        let hitOffset = (text as NSString).range(of: "剑气").location
        let sentenceRange = ReaderPageViewController.resolveSentenceRange(around: hitOffset, in: text)
        let extracted = (text as NSString).substring(with: sentenceRange)
        XCTAssertEqual(extracted, "第二句剑气纵横三万里！")

        let storageKey = "glassread.test.highlights.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: storageKey) }
        let store = ReaderHighlightStore(storageKey: storageKey)
        let book = BookItem(bookId: "hl_01", name: "剑来", author: "烽火", source: "番茄")
        let saved = store.addHighlight(
            book: book,
            chapterIndex: 2,
            chapterItemId: "item_2",
            chapterTitle: "第3章 问剑",
            charStart: 10,
            charLength: 12,
            excerpt: extracted,
            note: "名场面",
            color: .sky
        )
        XCTAssertEqual(store.highlights(for: book).count, 1)
        XCTAssertEqual(store.highlights(for: book).first?.note, "名场面")
        store.updateNote(id: saved.id, note: "二刷依旧震撼", color: .mint)
        XCTAssertEqual(store.highlights(for: book).first?.color, .mint)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("glassread_search_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let cache = OfflineChapterCache(baseDirectory: tmpDir)
        let ch0 = ChapterItem(index: 0, itemId: "s0", title: "第1章 起步")
        let ch1 = ChapterItem(index: 1, itemId: "s1", title: "第2章 破境")
        let p0 = ChapterContentPayload(bookId: "hl_01", itemId: "s0", title: ch0.title, paragraphs: [
            ParagraphBlock(id: 0, text: "少年背着木剑走出骊珠洞天，前方山路漫长，心中已有远方。")
        ])
        let p1 = ChapterContentPayload(bookId: "hl_01", itemId: "s1", title: ch1.title, paragraphs: [
            ParagraphBlock(id: 0, text: "这一夜剑气冲霄，整座小镇的灯火都在微风里摇曳生姿。")
        ])
        _ = await cache.saveChapter(p0, source: "番茄", bookId: "hl_01", tier: .permanent)
        _ = await cache.saveChapter(p1, source: "番茄", bookId: "hl_01", tier: .permanent)

        let hits = await cache.searchCachedChapters(source: "番茄", bookId: "hl_01", chapters: [ch0, ch1], query: "剑气")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].chapterIndex, 1)
        XCTAssertTrue(hits[0].snippet.contains("剑气"))
    }

    @MainActor
    func testBookshelfUpdateBadgeReadingDurationMostRecentlyReadAndWebDAVV2Backup() throws {
        let store = BookshelfStore()
        let oldBook = BookItem(bookId: "u_old_\(UUID().uuidString)", name: "A置顶旧书", author: "甲", source: "番茄")
        let recentBook = BookItem(bookId: "u_new_\(UUID().uuidString)", name: "Z最近在读", author: "乙", source: "起点")
        defer {
            store.removeBook(oldBook)
            store.removeBook(recentBook)
        }

        store.addOrUpdateBook(oldBook, groupName: "追更")
        store.togglePin(oldBook)
        store.addOrUpdateBook(recentBook, groupName: "全部")
        store.updateProgress(
            book: recentBook,
            chapterIndex: 5,
            chapterItemId: "c5",
            chapterTitle: "第6章",
            charOffset: 120,
            totalChapters: 20,
            persistImmediately: true
        )
        store.updateCatalogMeta(for: recentBook, totalChapters: 25, latestTitle: "第25章 大捷")
        XCTAssertEqual(store.entry(for: recentBook)?.unreadUpdateCount, 5)
        store.recordReadingDuration(for: recentBook, seconds: 125)
        XCTAssertGreaterThanOrEqual(store.entry(for: recentBook)?.readingSeconds ?? 0, 125)
        XCTAssertEqual(BookshelfStore.formatReadingDuration(3720), "1小时2分")

        // mostRecentlyReadEntry must ignore pin & title sort order and pick highest lastReadAt
        XCTAssertEqual(store.mostRecentlyReadEntry()?.id, recentBook.id)

        // Single-pass O(N) groupCounts matches expected count
        let counts = store.groupCounts()
        XCTAssertEqual(counts["全部"], store.entries.count)
        XCTAssertGreaterThanOrEqual(counts["追更"] ?? 0, 1)

        // removeBook must purge stale bookId from custom groups
        store.moveBooks(ids: [oldBook.id], toGroup: "追更")
        store.removeBook(oldBook)
        let remainingInGroup = store.groups.first(where: { $0.name == "追更" })?.bookIds ?? []
        XCTAssertFalse(remainingInGroup.contains(oldBook.bookId))

        // WebDAV Chinese folder path must percent-encode cleanly
        let cnURL = WebDAVClient.normalizeFolderURL(serverURL: "https://dav.jianguoyun.com/dav", folder: "我的小说备份/2027")
        XCTAssertNotNil(cnURL)
        XCTAssertTrue(cnURL?.absoluteString.contains("2027/") == true)

        // Backup snapshot schema v2 includes bookmarks & highlights and round-trips cleanly
        let bm = ReaderBookmark(bookKey: recentBook.id, chapterIndex: 5, chapterItemId: "c5", chapterTitle: "第6章", charOffset: 120, excerpt: "测试书签")
        let hl = ReaderHighlightNote(bookKey: recentBook.id, chapterIndex: 5, chapterItemId: "c5", chapterTitle: "第6章", charStart: 10, charLength: 8, excerpt: "测试划线", note: "批注")
        let snap = GlassReadBackupSnapshot(
            bookshelfEntries: [store.entry(for: recentBook)!],
            bookshelfGroups: [],
            readerSettings: ReaderSettings(),
            ttsSettings: TTSSettings(),
            bookSources: [],
            subscriptions: [],
            bookmarks: [bm],
            highlights: [hl],
            cachePolicy: CachePolicySettings()
        )
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(snap)
        let decoded = try BackupManager.decodeSnapshot(from: data)
        XCTAssertEqual(decoded.schemaVersion, 2)
        XCTAssertEqual(decoded.bookmarks?.count, 1)
        XCTAssertEqual(decoded.highlights?.count, 1)
        XCTAssertTrue(decoded.summaryText.contains("书签 1 条"))
        XCTAssertTrue(decoded.summaryText.contains("笔记 1 条"))
    }

    func testChapterLocatorExtractsChapterNumberAdaptiveCoverDurationAndWordEstimate() {
        XCTAssertEqual(ChapterLocator.extractChapterNumber("第128章 巅峰对决"), 128)
        XCTAssertEqual(ChapterLocator.extractChapterNumber("128. 决战之巅"), 128)
        let targetChapters = [
            ChapterItem(index: 0, itemId: "a", title: "第1章 开始"),
            ChapterItem(index: 1, itemId: "b", title: "128. 换源后新标题"),
            ChapterItem(index: 2, itemId: "c", title: "第129章 尾声")
        ]
        let matched = ChapterLocator.resolveInitialChapterIndex(
            chapters: targetChapters,
            savedItemId: "",
            savedTitle: "第128章 原书源完全不同标题",
            savedIndex: 0
        )
        XCTAssertEqual(matched, 1)

        let fastDur = ReaderHostViewController.adaptiveCoverDuration(remainingDistance: 200, velocity: 2400)
        let slowDur = ReaderHostViewController.adaptiveCoverDuration(remainingDistance: 360, velocity: 100)
        XCTAssertGreaterThanOrEqual(fastDur, 0.14)
        XCTAssertLessThanOrEqual(slowDur, 0.28)
        XCTAssertLessThan(fastDur, slowDur)

        let payload = ChapterContentPayload(
            bookId: "w1",
            itemId: "i1",
            title: "章",
            paragraphs: [ParagraphBlock(id: 0, text: String(repeating: "字", count: 900))]
        )
        let stats = ReaderHUDMetrics.chapterWordCountAndMinutes(payload: payload)
        XCTAssertEqual(stats.words, 900)
        XCTAssertEqual(stats.minutes, 2)
    }
}
