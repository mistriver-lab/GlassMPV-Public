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
                "last_chapter_item_id": "item_88",
                "last_chapter_title": "第88章 决战",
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
}
