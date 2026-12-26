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

        let urls = FanqieSyncService.fanqieDeepLinkURLs(bookId: "12345", itemId: "67890")
        XCTAssertTrue(urls.contains(where: { $0.absoluteString.contains("dragon1967://reader") }))
        XCTAssertTrue(urls.contains(where: { $0.absoluteString == "https://fanqienovel.com/reader/67890" }))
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
}
