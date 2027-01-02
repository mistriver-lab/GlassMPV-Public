import XCTest
@testable import GlassMusic

// MARK: - Null-tolerance regression tests
//
// Spotube v6.2.0 crashed with JsonDecodingException when Spotify returned
// biography.text = null for an artist. Every test below proves GlassMusic
// parses the same null-heavy payloads without crashing.

final class GlassMusicTests: XCTestCase {

    // MARK: Spotify null fields

    func testSpotifyArtistWithNullBiographyParses() throws {
        let json = """
        {
          "data": {
            "artistUnion": {
              "profile": {
                "biography": { "text": null, "type": "BIOGRAPHY" }
              }
            }
          }
        }
        """
        struct Wrapper: Decodable {
            struct Data: Decodable {
                var artistUnion: SpotifyArtist.Union?
                init(from decoder: Decoder) throws {
                    let c = try decoder.container(keyedBy: CodingKeys.self)
                    artistUnion = try c.decodeIfPresent(SpotifyArtist.Union.self, forKey: .artistUnion)
                }
                enum CodingKeys: String, CodingKey { case artistUnion }
            }
            var data: Data?
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                data = try c.decodeIfPresent(Data.self, forKey: .data)
            }
            enum CodingKeys: String, CodingKey { case data }
        }
        let decoded = try JSONDecoder().decode(Wrapper.self, from: Data(json.utf8))
        XCTAssertNil(decoded.data?.artistUnion?.profile?.biography?.text)
        XCTAssertEqual(decoded.data?.artistUnion?.profile?.biography?.type, "BIOGRAPHY")
    }

    func testSpotifyTrackWithNullFieldsParses() throws {
        let json = """
        {
          "id": "abc123",
          "name": "Test Song",
          "artists": null,
          "album": { "id": null, "name": null, "images": null, "artists": null },
          "duration_ms": null,
          "preview_url": null,
          "explicit": null,
          "popularity": null
        }
        """
        let track = try JSONDecoder().decode(SpotifyTrack.self, from: Data(json.utf8))
        XCTAssertEqual(track.id, "abc123")
        XCTAssertEqual(track.name, "Test Song")
        XCTAssertNil(track.artists)
        XCTAssertNil(track.durationMs)
        XCTAssertNil(track.previewURL)
        XCTAssertFalse(track.explicit)
        let appTrack = track.asTrack()
        XCTAssertEqual(appTrack.displayTitle, "Test Song")
        XCTAssertEqual(appTrack.displayArtist, "未知艺人")
        XCTAssertNil(appTrack.artworkURL)
    }

    func testSpotifyPlaylistWithNullDescriptionAndImagesParses() throws {
        let json = """
        {
          "id": "pl1",
          "name": "Discover Weekly",
          "description": null,
          "images": null,
          "tracks": { "total": null },
          "owner": null
        }
        """
        let playlist = try JSONDecoder().decode(SpotifyPlaylist.self, from: Data(json.utf8))
        XCTAssertEqual(playlist.name, "Discover Weekly")
        XCTAssertNil(playlist.description)
        XCTAssertNil(playlist.images)
        XCTAssertNil(playlist.trackCount)
        XCTAssertNil(playlist.ownerName)
    }

    func testSpotifyTrackMissingKeysEntirelyParses() throws {
        let json = "{}"
        let track = try JSONDecoder().decode(SpotifyTrack.self, from: Data(json.utf8))
        XCTAssertEqual(track.id, "")
        XCTAssertEqual(track.asTrack().displayTitle, "未知歌曲")
    }

    // MARK: LRC parser

    func testLRCParserHandlesMalformedLines() throws {
        let lrc = """
        [offset:+500]
        [00:01.00]Hello
        this line has no timestamp
        [bad timestamp]
        [00:05.00]
        [00:10.00]World
        [ti:Some Title]
        """
        let lines = LyricParser.parse(lrc)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].text, "Hello")
        XCTAssertEqual(lines[0].time, 1.5, accuracy: 0.001)
        XCTAssertEqual(lines[1].text, "World")
        XCTAssertEqual(lines[1].time, 10.5, accuracy: 0.001)
    }

    func testLRCParserMultipleTimestampsOnOneLine() throws {
        let lines = LyricParser.parse("[00:01.00][00:05.00]Chorus")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].time, 1.0, accuracy: 0.001)
        XCTAssertEqual(lines[1].time, 5.0, accuracy: 0.001)
        XCTAssertEqual(lines[0].text, "Chorus")
        XCTAssertEqual(lines[1].text, "Chorus")
    }

    func testLRCParserEmptyAndNilInput() throws {
        XCTAssertTrue(LyricParser.parse(nil).isEmpty)
        XCTAssertTrue(LyricParser.parse("").isEmpty)
        XCTAssertTrue(LyricParser.parse("[ti:Only metadata]").isEmpty)
    }

    func testLyricsLineAtTime() throws {
        let lines = LyricParser.parse("[00:00.00]A\n[00:05.00]B\n[00:10.00]C")
        XCTAssertEqual(LyricParser.lineIndex(at: 0, in: lines), 0)
        XCTAssertEqual(LyricParser.lineIndex(at: 7, in: lines), 1)
        XCTAssertEqual(LyricParser.lineIndex(at: 12, in: lines), 2)
        XCTAssertNil(LyricParser.lineIndex(at: 3, in: []))
    }

    func testPlainLyricsFallback() throws {
        let lines = LyricParser.parsePlain("line one\n\nline two")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].time, -1)
        XCTAssertEqual(lines[1].text, "line two")
    }

    // MARK: Audio source selection (AVPlayer cannot play Opus/WebM)

    func testPipedStreamSelectionPrefersM4AOverOpus() throws {
        let json = """
        {
          "audioStreams": [
            { "url": "https://example.com/opus.webm", "format": "WEBM", "mimeType": "audio/webm; codecs=opus", "bitrate": 160000 },
            { "url": "https://example.com/aac128.m4a", "format": "M4A", "mimeType": "audio/mp4", "bitrate": 128000 },
            { "url": "https://example.com/aac256.m4a", "format": "M4A", "mimeType": "audio/mp4", "bitrate": 256000 }
          ]
        }
        """
        let response = try JSONDecoder().decode(PipedStreamsResponse.self, from: Data(json.utf8))
        let best = AudioService.bestMP4AudioURL(from: response.audioStreams)
        XCTAssertEqual(best?.absoluteString, "https://example.com/aac256.m4a")
    }

    func testPipedStreamSelectionReturnsNilWhenOnlyOpus() throws {
        let json = """
        { "audioStreams": [
            { "url": "https://example.com/opus.webm", "format": "WEBM", "mimeType": "audio/webm; codecs=opus", "bitrate": 160000 }
        ] }
        """
        let response = try JSONDecoder().decode(PipedStreamsResponse.self, from: Data(json.utf8))
        XCTAssertNil(AudioService.bestMP4AudioURL(from: response.audioStreams))
    }

    // MARK: Spotube matching score (v0.4 real audio)

    func testMatchingScorePerfectMatchIsConfident() {
        let score = RealAudioService.score(
            candidateTitle: "稻香",
            uploader: "周杰伦",
            duration: 224,
            expectedTitle: "稻香",
            expectedArtist: "周杰伦",
            expectedAlbum: "魔杰座",
            expectedDuration: 223
        )
        XCTAssertGreaterThanOrEqual(score, 0.6)
    }

    func testMatchingScoreWrongSongIsBelowThreshold() {
        let score = RealAudioService.score(
            candidateTitle: "青花瓷",
            uploader: "林俊杰",
            duration: 239,
            expectedTitle: "稻香",
            expectedArtist: "周杰伦",
            expectedAlbum: "魔杰座",
            expectedDuration: 223
        )
        XCTAssertLessThan(score, 0.3)
    }

    func testMatchingScoreDurationWithinTenSecondsAddsPoints() {
        let close = RealAudioService.score(
            candidateTitle: "稻香",
            uploader: "周杰伦",
            duration: 224,
            expectedTitle: "稻香",
            expectedArtist: "周杰伦",
            expectedAlbum: "",
            expectedDuration: 223
        )
        let far = RealAudioService.score(
            candidateTitle: "稻香",
            uploader: "周杰伦",
            duration: 300,
            expectedTitle: "稻香",
            expectedArtist: "周杰伦",
            expectedAlbum: "",
            expectedDuration: 223
        )
        XCTAssertGreaterThan(close, far)
    }

    func testParseQuerySplitsTitleAndArtist() {
        let parsed = RealAudioService.parseQuery("稻香 周杰伦")
        XCTAssertEqual(parsed.title, "稻香")
        XCTAssertEqual(parsed.artist, "周杰伦")
        let single = RealAudioService.parseQuery("稻香")
        XCTAssertEqual(single.title, "稻香")
        XCTAssertEqual(single.artist, "")
    }

    func testPipedStreamSelectionPrefersItag140() throws {
        let json = """
        {
          "audioStreams": [
            { "url": "https://example.com/aac256.m4a", "format": "M4A", "mimeType": "audio/mp4", "bitrate": 256000, "itag": 139 },
            { "url": "https://example.com/aac140.m4a", "format": "M4A", "mimeType": "audio/mp4", "bitrate": 130000, "itag": 140 }
          ]
        }
        """
        let response = try JSONDecoder().decode(PipedStreamsResponse.self, from: Data(json.utf8))
        let best = AudioService.bestMP4AudioURL(from: response.audioStreams)
        XCTAssertEqual(best?.absoluteString, "https://example.com/aac140.m4a")
    }

    func testPipedErrorResponseParsesNullTolerantly() throws {
        let json = """
        { "error": "org.schabi.newpipe.extractor.exceptions.SignInConfirmNotBotException: blocked" }
        """
        let response = try JSONDecoder().decode(PipedErrorResponse.self, from: Data(json.utf8))
        XCTAssertNotNil(response.error)
        let empty = try JSONDecoder().decode(PipedErrorResponse.self, from: Data("{}".utf8))
        XCTAssertNil(empty.error)
    }

    // MARK: v0.5 real audio architecture & regression tests

    func testScoreQueryMatchHandlesSingleKeywordAndReversedOrder() {
        let single = RealAudioService.scoreQueryMatch(
            candidateTitle: "稻香",
            uploader: "周杰伦",
            duration: 223,
            rawQuery: "稻香"
        )
        XCTAssertGreaterThanOrEqual(single, 0.6)

        let reversed = RealAudioService.scoreQueryMatch(
            candidateTitle: "稻香",
            uploader: "周杰伦",
            duration: 223,
            rawQuery: "周杰伦 稻香"
        )
        XCTAssertGreaterThanOrEqual(reversed, 0.6)
    }

    func testInnerTubeExtractionPrefersItag140AndFallsBackToHLS() {
        let aacJSON: [String: Any] = [
            "streamingData": [
                "adaptiveFormats": [
                    ["itag": 139, "mimeType": "audio/mp4; codecs=mp4a", "bitrate": 256000, "url": "https://example.com/139.m4a"],
                    ["itag": 140, "mimeType": "audio/mp4; codecs=mp4a", "bitrate": 130000, "url": "https://example.com/140.m4a"],
                ]
            ]
        ]
        let aac = AudioService.extractInnerTubeAudio(from: aacJSON)
        XCTAssertEqual(aac?.url.absoluteString, "https://example.com/140.m4a")
        XCTAssertEqual(aac?.format, .aacMP4)

        let sabrHLSJSON: [String: Any] = [
            "streamingData": [
                "adaptiveFormats": [
                    ["itag": 140, "mimeType": "audio/mp4; codecs=mp4a", "bitrate": 130000]
                ],
                "hlsManifestUrl": "https://example.com/stream.m3u8"
            ]
        ]
        let hls = AudioService.extractInnerTubeAudio(from: sabrHLSJSON)
        XCTAssertEqual(hls?.url.absoluteString, "https://example.com/stream.m3u8")
        XCTAssertEqual(hls?.format, .hls)
    }

    func testCustomResolverResponseNullToleranceAndURLNormalization() throws {
        let empty = try JSONDecoder().decode(CustomResolverResponse.self, from: Data("{}".utf8))
        XCTAssertNil(empty.url)
        XCTAssertNil(empty.error)

        let fullJSON = """
        { "url": "https://example.com/a.m4a", "format": "aac", "headers": { "User-Agent": "Test" }, "provider": "local-node", "error": null }
        """
        let full = try JSONDecoder().decode(CustomResolverResponse.self, from: Data(fullJSON.utf8))
        XCTAssertEqual(full.url, "https://example.com/a.m4a")
        XCTAssertEqual(full.headers?["User-Agent"], "Test")

        XCTAssertEqual(CustomResolverConfig.normalizedBaseURL(" 192.168.1.5:8787/ ")?.absoluteString, "http://192.168.1.5:8787")
        XCTAssertEqual(CustomResolverConfig.normalizedBaseURL("https://audio.example.com/")?.absoluteString, "https://audio.example.com")
        XCTAssertNil(CustomResolverConfig.normalizedBaseURL("   "))
    }

    func testNetEasePlayerItemDecodesTimeField() throws {
        let json = """
        { "data": [{ "id": 123, "url": "https://example.com/song.mp3", "br": 128000, "time": 30000 }] }
        """
        let decoded = try JSONDecoder().decode(NetEasePlayerResponse.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.data?.first?.time, 30000)
    }

    func testSpotifyFormEncodingEscapesReservedCharacters() throws {
        let encoded = SpotifyService.formEncoded(["code": "a+b&c=d", "grant_type": "authorization_code"])
        let text = try XCTUnwrap(encoded.flatMap { String(data: $0, encoding: .utf8) })
        XCTAssertEqual(text, "code=a%2Bb%26c%3Dd&grant_type=authorization_code")
    }

    func testAudioDiagnosticsStoreRecordsAndClearsErrors() async {
        await AudioDiagnosticsStore.shared.clearErrors()
        await AudioDiagnosticsStore.shared.recordFailure(provider: "Piped", reason: "timeout")
        let failed = await AudioDiagnosticsStore.shared.snapshot()
        XCTAssertEqual(failed.lastResolveError, "[Piped] timeout")
        await AudioDiagnosticsStore.shared.recordSuccess(provider: "custom:local")
        let ok = await AudioDiagnosticsStore.shared.snapshot()
        XCTAssertNil(ok.lastResolveError)
        XCTAssertEqual(ok.lastProviderDetail, "custom:local")
    }

    // MARK: Artist Normalizer & Anti-Instrumental Guard

    func testArtistNormalizerUnifiesChineseEnglishAndSeparators() {
        XCTAssertEqual(ArtistNormalizer.normalize("Jay Chou, Landy Wen"), "周杰伦 / 温岚")
        XCTAssertEqual(ArtistNormalizer.normalize("Stefanie Sun"), "孙燕姿")
        XCTAssertEqual(ArtistNormalizer.normalize("周杰伦 (Jay Chou)"), "周杰伦")
        XCTAssertEqual(ArtistNormalizer.primaryArtist(from: "Jay Chou feat. Landy Wen"), "周杰伦")
        XCTAssertEqual(ArtistNormalizer.audioSearchQuery(title: "屋顶 (Remastered)", artist: "Jay Chou, Landy Wen"), "屋顶 周杰伦")
    }

    func testStrictAntiInstrumentalRejectsKaraokeAndCovers() {
        XCTAssertTrue(AudioService.isLikelyNonOriginal(candidateTitle: "屋顶 KTV 伴奏", expectedTitle: "屋顶"))
        XCTAssertTrue(AudioService.isLikelyNonOriginal(candidateTitle: "屋顶 纯音乐 钢琴版", expectedTitle: "屋顶"))
        XCTAssertTrue(AudioService.isLikelyNonOriginal(candidateTitle: "屋顶 降调 翻唱", expectedTitle: "屋顶"))
        XCTAssertFalse(AudioService.isLikelyNonOriginal(candidateTitle: "周杰伦 温岚 - 屋顶 官方原版 无损", expectedTitle: "屋顶"))
        // If user explicitly wants instrumental, allow it
        XCTAssertFalse(AudioService.isLikelyNonOriginal(candidateTitle: "屋顶 伴奏", expectedTitle: "屋顶 伴奏"))
    }

    // MARK: v0.6 PublicMetadata, AppLogger & AudioCandidate regression tests

    func testExtractSpotifyPlaylistIDHandlesURLURIAndRawID() {
        XCTAssertEqual(
            PublicMetadataService.extractSpotifyPlaylistID(from: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc"),
            "37i9dQZF1DXcBWIGoYBM5M"
        )
        XCTAssertEqual(
            PublicMetadataService.extractSpotifyPlaylistID(from: "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"),
            "37i9dQZF1DXcBWIGoYBM5M"
        )
        XCTAssertEqual(
            PublicMetadataService.extractSpotifyPlaylistID(from: "37i9dQZF1DXcBWIGoYBM5M"),
            "37i9dQZF1DXcBWIGoYBM5M"
        )
        XCTAssertNil(PublicMetadataService.extractSpotifyPlaylistID(from: "https://example.com/not-spotify"))
    }

    func testAppLoggerRecordsExportsAndClears() async {
        await AppLogger.shared.clear()
        await AppLogger.shared.log(.player, "unit-test-probe")
        let entries = await AppLogger.shared.recentEntries()
        XCTAssertEqual(entries.first?.category, .player)
        XCTAssertEqual(entries.first?.message, "unit-test-probe")
        let exported = await AppLogger.shared.exportText()
        XCTAssertTrue(exported.contains("unit-test-probe"))
        await AppLogger.shared.clear()
        let afterClear = await AppLogger.shared.recentEntries()
        XCTAssertTrue(afterClear.isEmpty)
    }

    func testAudioCandidateAndBilingualLyricLineConstructCleanly() {
        let cand = AudioService.AudioCandidate(
            id: "yt:abc",
            title: "稻香",
            artist: "周杰伦",
            duration: 223,
            source: .youtube,
            confidence: 0.9,
            videoID: "abc",
            neteaseSongID: nil
        )
        XCTAssertEqual(cand.source, .youtube)
        let line = LyricLine(index: 0, time: 1.5, text: "Hello", translation: "你好")
        XCTAssertEqual(line.translation, "你好")
    }

    func testYouTubeGoogleVideoURLSanitizerStripsChunkParamsAndBlocksSABR() {
        let chunked = "https://rr1---sn-abcd.googlevideo.com/videoplayback?expire=1760000000&itag=140&mime=audio%2Fmp4&range=0-65535&rn=2&rbuf=0&pot=abc123"
        let cleaned = YouTubeWebExtractor.sanitizeGoogleVideoURL(chunked)
        XCTAssertNotNil(cleaned)
        let cleanedStr = cleaned?.absoluteString ?? ""
        XCTAssertTrue(cleanedStr.contains("itag=140"))
        XCTAssertTrue(cleanedStr.contains("pot=abc123"))
        XCTAssertFalse(cleanedStr.contains("range="))
        XCTAssertFalse(cleanedStr.contains("rn="))
        XCTAssertFalse(cleanedStr.contains("rbuf="))

        let sabr = "https://rr1---sn-abcd.googlevideo.com/videoplayback?expire=1760000000&sabr=1&itag=140"
        XCTAssertNil(YouTubeWebExtractor.sanitizeGoogleVideoURL(sabr))
        let ump = "https://rr1---sn-abcd.googlevideo.com/videoplayback?expire=1760000000&ump=1&itag=140"
        XCTAssertNil(YouTubeWebExtractor.sanitizeGoogleVideoURL(ump))
        let webm = "https://rr1---sn-abcd.googlevideo.com/videoplayback?expire=1760000000&itag=251&mime=audio%2Fwebm"
        XCTAssertNil(YouTubeWebExtractor.sanitizeGoogleVideoURL(webm))
        let adStream = "https://rr1---sn-abcd.googlevideo.com/videoplayback?expire=1760000000&itag=18&adformat=2_2_1"
        XCTAssertNil(YouTubeWebExtractor.sanitizeGoogleVideoURL(adStream))

        if let cleaned {
            let meta = YouTubeWebExtractor.summarizeStreamURL(cleaned)
            XCTAssertTrue(meta.contains("itag=140"))
            XCTAssertTrue(meta.contains("mime=audio/mp4"))
        }
    }

    func testAudioServiceDetectsTransientNetworkErrors() {
        let connLost = NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)
        XCTAssertTrue(AudioService.isTransientNetworkError(connLost))
        let wrapped = NSError(
            domain: "AVFoundationErrorDomain",
            code: -11800,
            userInfo: [NSUnderlyingErrorKey: connLost]
        )
        XCTAssertTrue(AudioService.isTransientNetworkError(wrapped))
        let nonTransient = NSError(domain: "AVFoundationErrorDomain", code: -11828)
        XCTAssertFalse(AudioService.isTransientNetworkError(nonTransient))
    }

    func testYouTubeAuthHelperGeneratesSAPISIDHASH() {
        let cookie = "VISITOR_INFO1_LIVE=xyz; SAPISID=abc123token; SID=sidval"
        XCTAssertEqual(YouTubeAuthHelper.extractCookieValue(named: "SAPISID", from: cookie), "abc123token")
        let header = YouTubeAuthHelper.sapisidHashHeader(
            sapisid: "abc123token",
            origin: "https://www.youtube.com",
            timestamp: 1700000000
        )
        XCTAssertTrue(header.hasPrefix("SAPISIDHASH 1700000000_"))
        XCTAssertEqual(header.count, "SAPISIDHASH 1700000000_".count + 40)
    }

    func testOriginalityFilterPenalizesCoversAndRewardsOfficialAudio() {
        XCTAssertTrue(AudioService.isLikelyNonOriginal(candidateTitle: "华晨宇 - 烟火里的尘埃（钢琴翻唱版）", expectedTitle: "烟火里的尘埃"))
        XCTAssertTrue(AudioService.isLikelyNonOriginal(candidateTitle: "烟火里的尘埃 KTV伴奏", expectedTitle: "烟火里的尘埃"))
        XCTAssertFalse(AudioService.isLikelyNonOriginal(candidateTitle: "华晨宇《烟火里的尘埃》官方MV Hi-Res", expectedTitle: "烟火里的尘埃"))
        XCTAssertGreaterThan(
            AudioService.originalityAdjustment(candidateTitle: "华晨宇 烟火里的尘埃 官方原版", expectedTitle: "烟火里的尘埃"),
            AudioService.originalityAdjustment(candidateTitle: "烟火里的尘埃 吉他弹唱翻唱", expectedTitle: "烟火里的尘埃")
        )
    }

    func testQQMusicAndYouTubePlaylistIDExtractionAndPlatformTagging() {
        XCTAssertEqual(QQMusicSyncPlugin.extractPlaylistID(from: "https://y.qq.com/n/ryqq/playlist/7463829102"), "7463829102")
        XCTAssertEqual(QQMusicSyncPlugin.extractPlaylistID(from: "7463829102"), "7463829102")
        XCTAssertEqual(YouTubeSyncPlugin.extractPlaylistID(from: "https://www.youtube.com/playlist?list=PL4fGSI1pDJn5kI81J1fYWK5eZRl1zJ5kM"), "PL4fGSI1pDJn5kI81J1fYWK5eZRl1zJ5kM")
        XCTAssertEqual(LocalPlaylist(id: "plugin:qq:123", name: "QQ").platform, .qqMusic)
        XCTAssertEqual(LocalPlaylist(id: "plugin:netease:123", name: "NE").platform, .netease)
        XCTAssertEqual(LocalPlaylist(id: "plugin:spotify:123", name: "SP").platform, .spotify)
        XCTAssertEqual(LocalPlaylist(id: "plugin:youtube:123", name: "YT").platform, .youtube)
        XCTAssertEqual(LocalPlaylist(id: "local-1", name: "Local").platform, .local)
    }

    func testSpotifyBalancedShuffleAnchorsCurrentAndSpreadsArtists() {
        var tracks: [Track] = []
        for i in 0..<5 {
            tracks.append(Track(id: "a\(i)", title: "Song A\(i)", artist: "孙燕姿", album: "未完成"))
        }
        for i in 0..<5 {
            tracks.append(Track(id: "b\(i)", title: "Song B\(i)", artist: "周杰伦", album: "叶惠美"))
        }
        for i in 0..<5 {
            tracks.append(Track(id: "c\(i)", title: "Song C\(i)", artist: "陈奕迅", album: "U87"))
        }
        let order = ShuffleEngine.generateOrder(
            tracks: tracks,
            currentIndex: 2,
            algorithm: .spotifyBalanced
        )
        XCTAssertEqual(order.count, tracks.count)
        XCTAssertEqual(order.first, 2)
        XCTAssertEqual(Set(order).count, tracks.count)

        // Verify no artist forms a 3-in-a-row cluster under Spotify balanced spread.
        var maxRun = 1
        var currentRun = 1
        for pos in 1..<order.count {
            if tracks[order[pos]].artist == tracks[order[pos - 1]].artist {
                currentRun += 1
                maxRun = max(maxRun, currentRun)
            } else {
                currentRun = 1
            }
        }
        XCTAssertLessThanOrEqual(maxRun, 2, "Spotify balanced shuffle should spread identical artists apart")
    }

    func testSpotifySmartShuffleGeneratesCompleteValidPermutation() {
        let tracks = (0..<8).map { i in
            Track(id: "t\(i)", title: "Track \(i)", artist: "Artist \(i % 3)", album: "Album")
        }
        let order = ShuffleEngine.generateOrder(
            tracks: tracks,
            currentIndex: 0,
            algorithm: .spotifySmart,
            likedIDs: ["t3", "t6"],
            recentIDs: ["t1", "t2"]
        )
        XCTAssertEqual(order.count, tracks.count)
        XCTAssertEqual(order.first, 0)
        XCTAssertEqual(Set(order).count, tracks.count)
    }

    func testWordSyncedLyricsParsingForNetEaseYRCAndEnhancedLRC() {
        let yrc = "[12500,3200](12500,600,0)我(13100,800,0)不(13900,1800,0)难过"
        let yrcLines = LyricParser.parseNetEaseYRC(yrc)
        XCTAssertEqual(yrcLines.count, 1)
        XCTAssertEqual(yrcLines[0].text, "我不难过")
        XCTAssertEqual(yrcLines[0].words.count, 3)
        XCTAssertEqual(yrcLines[0].words[0].text, "我")
        XCTAssertEqual(yrcLines[0].words[1].startTime, 13.1, accuracy: 0.01)

        let enhanced = "[00:10.00]<00:10.00>Hello <00:10.50>world"
        let enhancedLines = LyricParser.parse(enhanced)
        XCTAssertEqual(enhancedLines.count, 1)
        XCTAssertEqual(enhancedLines[0].text, "Hello world")
        XCTAssertEqual(enhancedLines[0].words.count, 2)
    }

    @MainActor
    func testHomeLayoutStoreVisibilityOrderAndPersistence() {
        let suiteName = "GlassMusicTests.homeLayout.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = HomeLayoutStore(defaults: defaults)
        XCTAssertEqual(store.recommendationSource, .spotify)
        XCTAssertTrue(store.isVisible(.quickGrid))

        store.setVisible(false, for: .recent)
        store.recommendationSource = .netease
        store.moveSections(from: IndexSet(integer: 0), to: 3)

        let reloaded = HomeLayoutStore(defaults: defaults)
        XCTAssertFalse(reloaded.isVisible(.recent))
        XCTAssertEqual(reloaded.recommendationSource, .netease)
        XCTAssertEqual(reloaded.sectionOrder, store.sectionOrder)

        reloaded.resetToDefault()
        XCTAssertTrue(reloaded.isVisible(.recent))
        XCTAssertEqual(reloaded.recommendationSource, .spotify)
    }

    func testStrictMatchingRejectsCoversWrongArtistsAndSingleCharHits() {
        // Reject single-char reverse-contains false match
        let singleChar = RealAudioService.score(
            candidateTitle: "爱",
            uploader: "某路人",
            duration: 210,
            expectedTitle: "爱在西元前",
            expectedArtist: "周杰伦",
            expectedAlbum: "",
            expectedDuration: 214
        )
        XCTAssertEqual(singleChar, 0.0)

        // Reject same title by completely different artist on UGC platform
        XCTAssertFalse(
            RealAudioService.matchesExpectedArtist(
                candidateTitle: "《晴天》治愈女声",
                uploader: "小明爱唱歌",
                expectedArtist: "周杰伦"
            )
        )

        // Expanded anti-cover keywords + word-boundary safety
        XCTAssertTrue(AudioService.isLikelyNonOriginal(candidateTitle: "晴天 女生版 弹唱", expectedTitle: "晴天"))
        XCTAssertTrue(AudioService.isLikelyNonOriginal(candidateTitle: "晴天 AI 翻自周杰伦", expectedTitle: "晴天"))
        XCTAssertTrue(AudioService.isLikelyNonOriginal(candidateTitle: "Love Story (Slowed + Reverb)", expectedTitle: "Love Story"))
        // Must not false-positive on normal English words containing "ai" or "by"
        XCTAssertFalse(AudioService.isLikelyNonOriginal(candidateTitle: "Rain On Me - Lady Gaga", expectedTitle: "Rain On Me"))
        XCTAssertFalse(AudioService.isLikelyNonOriginal(candidateTitle: "Baby - Justin Bieber", expectedTitle: "Baby"))
    }

    func testTraditionalChineseScoreMatchesSimplifiedBilibiliTitle() {
        let score = RealAudioService.score(
            candidateTitle: "孙燕姿 - 当冬夜渐暖 官方高清MV",
            uploader: "华纳音乐",
            duration: 288,
            expectedTitle: "當冬夜漸暖",
            expectedArtist: "孙燕姿",
            expectedAlbum: "是時候",
            expectedDuration: 289
        )
        XCTAssertGreaterThanOrEqual(score, 0.70)
    }

    func testFeaturedArtistExtractedFromTrackTitle() {
        let track = Track(
            id: "itunes:1",
            title: "Despacito (Mandarin Version) [feat. JJ Lin]",
            artist: "Luis Fonsi"
        )
        XCTAssertEqual(track.artistList, ["Luis Fonsi", "林俊杰"])
        XCTAssertEqual(track.displayArtist, "Luis Fonsi / 林俊杰")

        let track2 = Track(
            id: "itunes:2",
            title: "千里之外 (feat. 費玉清)",
            artist: "周杰倫"
        )
        XCTAssertEqual(track2.artistList, ["周杰伦", "费玉清"])
        XCTAssertEqual(track2.displayArtist, "周杰伦 / 费玉清")
    }

    func testQishuiAndQQLinkExtraction() {
        XCTAssertEqual(QQMusicSyncPlugin.extractPlaylistID(from: "https://y.qq.com/n/ryqq/playlist/87654321"), "87654321")
        XCTAssertEqual(
            QishuiSyncPlugin.extractShareURL(from: "分享歌单 https://qishui.douyin.com/s/abcdefg/ 快来听")?.absoluteString,
            "https://qishui.douyin.com/s/abcdefg/"
        )
    }

    func testLoginPlatformEndpointsForQQAndQishui() {
        XCTAssertTrue(LoginPlatform.qqMusic.loginURL.absoluteString.contains("qq.com"))
        XCTAssertFalse(LoginPlatform.qqMusic.prefersDesktopMode)
        XCTAssertTrue(LoginPlatform.qishui.loginURL.absoluteString.contains("douyin.com"))
        // Qishui uses desktop mode so music.douyin.com/qishui opens the full web login modal.
        XCTAssertTrue(LoginPlatform.qishui.prefersDesktopMode)
    }

    @MainActor
    func testInfiniteAutoplayExtendsQueueWithoutDuplicates() async {
        let manager = AudioPlayerManager()
        let seed = Track(id: "ne:1001", title: "晴天", artist: "周杰伦")
        let rec1 = Track(id: "ne:1002", title: "七里香", artist: "周杰伦")
        let rec2 = Track(id: "ne:1003", title: "江南", artist: "林俊杰")
        let dupSeed = Track(id: "ne:1001", title: "晴天", artist: "周杰伦")

        manager.autoPlayEnabled = true
        manager.relatedTracksProvider = { _, _, _ in
            [dupSeed, rec1, rec2]
        }
        await manager.play(track: seed, in: [seed])
        let added = await manager.extendQueueIfNeeded(seed: seed, force: true)
        XCTAssertTrue(added >= 0)
        XCTAssertTrue(manager.queue.contains(where: { $0.id == "ne:1002" }))
        XCTAssertTrue(manager.queue.contains(where: { $0.id == "ne:1003" }))
        XCTAssertEqual(manager.queue.filter { $0.id == "ne:1001" }.count, 1)
        XCTAssertTrue(manager.autoPlayAddedIDs.contains("ne:1002"))

        manager.clearUpcomingQueue()
        XCTAssertEqual(manager.queue.count, 1)
        XCTAssertTrue(manager.autoPlayAddedIDs.isEmpty)
    }

    func testSpotifyEmbedPlaylistParserExtractsAlgorithmicDailyMixTracks() {
        let html = """
        <html><head></head><body>
        <script id="__NEXT_DATA__" type="application/json">
        {"props":{"pageProps":{"state":{"data":{"entity":{
          "name":"每日推荐 1",
          "coverArt":{"sources":[{"url":"https://i.scdn.co/image/daily-mix-1"}]},
          "trackList":[
            {"uri":"spotify:track:4cOdK2wGLETKBW3PvgPWqT","title":"晴天","subtitle":"周杰伦","duration":269000},
            {"uri":"spotify:track:7ouMYWpwJ422jRcDASZB7P","title":"夜曲","subtitle":"周杰伦\u{00A0}·\u{00A0}十一月的萧邦","duration":226000},
            {"uri":"spotify:track:4cOdK2wGLETKBW3PvgPWqT","title":"晴天","subtitle":"周杰伦","duration":269000}
          ]
        }}}}}}
        </script></body></html>
        """
        let tracks = SpotifyService.parseEmbedPlaylistTracks(from: html)
        XCTAssertEqual(tracks.count, 2, "Should parse and deduplicate tracks from Spotify Embed __NEXT_DATA__")
        XCTAssertEqual(tracks[0].id, "sp:4cOdK2wGLETKBW3PvgPWqT")
        XCTAssertEqual(tracks[0].title, "晴天")
        XCTAssertEqual(tracks[0].duration ?? 0, 269.0, accuracy: 0.1)
        XCTAssertEqual(tracks[0].artworkURL?.absoluteString, "https://i.scdn.co/image/daily-mix-1")
        XCTAssertEqual(tracks[1].id, "sp:7ouMYWpwJ422jRcDASZB7P")
    }

    func testSpotifyRadioSeedToPlaylistJSONParser() {
        let json = """
        {"mediaItems":[{"uri":"spotify:playlist:37i9dQZF1E8AbCdEfGhIjK"}]}
        """.data(using: .utf8)!
        XCTAssertEqual(
            AutoRecommendEngine.parseSpotifyRadioPlaylistID(from: json),
            "37i9dQZF1E8AbCdEfGhIjK"
        )
    }

    func testNetEaseTrackIDsChunkingAndFullOrderPreservation() {
        let orderedIDs = Array(1...450)
        let chunks = NetEaseSyncPlugin.chunkIDs(orderedIDs, size: 200)
        XCTAssertEqual(chunks.count, 3)
        XCTAssertEqual(chunks[0].count, 200)
        XCTAssertEqual(chunks[1].count, 200)
        XCTAssertEqual(chunks[2].count, 50)

        // Simulate server truncating initial `tracks` to first 20 while `trackIds` has 450
        var initial: [Int: Track] = [:]
        var fetched: [Int: Track] = [:]
        for id in 1...20 {
            initial[id] = Track(id: "ne:\(id)", title: "Song \(id)", artist: "Artist")
        }
        for id in 21...450 {
            fetched[id] = Track(id: "ne:\(id)", title: "Song \(id)", artist: "Artist")
        }

        let merged = NetEaseSyncPlugin.mergeOrderedTracks(
            orderedIDs: orderedIDs,
            initialByID: initial,
            fetchedByID: fetched
        )
        XCTAssertEqual(merged.count, 450, "Full NetEase playlist count must match trackIds rather than truncated tracks")
        XCTAssertEqual(merged.first?.id, "ne:1")
        XCTAssertEqual(merged[20].id, "ne:21")
        XCTAssertEqual(merged.last?.id, "ne:450")
    }

    @MainActor
    func testAutoplayCoalescesConcurrentExtensionAndSupportsQueueMove() async {
        let manager = AudioPlayerManager()
        let t1 = Track(id: "t1", title: "One", artist: "A")
        let t2 = Track(id: "t2", title: "Two", artist: "B")
        let t3 = Track(id: "t3", title: "Three", artist: "C")
        let t4 = Track(id: "t4", title: "Four", artist: "E")
        let rec = Track(id: "rec1", title: "Recommended", artist: "D")

        manager.autoPlayEnabled = false
        manager.shuffleEnabled = false
        await manager.play(track: t1, in: [t1, t2, t3, t4])

        // Test drag-to-reorder upcoming tracks: move t3 before t2
        let upcoming = manager.upcomingQueueEntries
        XCTAssertEqual(upcoming.map(\.track.id), ["t2", "t3", "t4"])
        manager.moveUpcomingTrack(entries: upcoming, fromOffsets: IndexSet(integer: 1), toOffset: 0)
        XCTAssertEqual(manager.upcomingQueueEntries.map(\.track.id), ["t3", "t2", "t4"])

        // Enable autoplay and test concurrent extendQueueIfNeeded coalescing (must await in-flight task, never return 0 prematurely)
        manager.autoPlayEnabled = true
        manager.relatedTracksProvider = { _, _, _ in
            try? await Task.sleep(nanoseconds: 120_000_000)
            return [rec]
        }
        async let first = manager.extendQueueIfNeeded(seed: t1, force: true)
        async let second = manager.extendQueueIfNeeded(seed: t1, force: true)
        let (r1, r2) = await (first, second)
        XCTAssertEqual(r1, 1)
        XCTAssertEqual(r2, 1)
        XCTAssertTrue(manager.queue.contains(where: { $0.id == "rec1" }))
    }

    func testQQPTQRTokenHash33() {
        let t1 = PlatformQRLoginService.ptqrToken(for: "abc123def456")
        let t2 = PlatformQRLoginService.ptqrToken(for: "abc123def456")
        let t3 = PlatformQRLoginService.ptqrToken(for: "different_qrsig")
        XCTAssertEqual(t1, t2)
        XCTAssertGreaterThanOrEqual(t1, 0)
        XCTAssertLessThanOrEqual(t1, 2_147_483_647)
        XCTAssertNotEqual(t1, t3)
    }

    func testLoginPlatformDesktopAndQRConfig() {
        XCTAssertTrue(LoginPlatform.qishui.prefersDesktopMode)
        XCTAssertTrue(LoginPlatform.qishui.loginURL.absoluteString.contains("douyin.com"))
        XCTAssertFalse(LoginPlatform.qqMusic.prefersDesktopMode)
        XCTAssertTrue(PlatformQRLoginService.supportsNativeQR(.qqMusic))
        XCTAssertTrue(PlatformQRLoginService.supportsNativeQR(.netease))
        XCTAssertFalse(PlatformQRLoginService.supportsNativeQR(.qishui))
        XCTAssertFalse(PlatformQRLoginService.supportsNativeQR(.spotify))
    }

    func testNetworkRegionDetectorCountryAndTraceParsing() {
        XCTAssertFalse(NetworkRegionDetector.isOverseasCountryCode("CN"))
        XCTAssertFalse(NetworkRegionDetector.isOverseasCountryCode("cn"))
        XCTAssertTrue(NetworkRegionDetector.isOverseasCountryCode("HK"))
        XCTAssertTrue(NetworkRegionDetector.isOverseasCountryCode("MO"))
        XCTAssertTrue(NetworkRegionDetector.isOverseasCountryCode("TW"))
        XCTAssertTrue(NetworkRegionDetector.isOverseasCountryCode("US"))
        let sampleTrace = "fl=123f45\nh=www.cloudflare.com\nloc=HK\ntls=TLSv1.3\n"
        XCTAssertEqual(NetworkRegionDetector.parseCloudflareCountryCode(from: sampleTrace), "HK")
    }

    func testLyricsServiceScoreCandidatePrefersExactStudioMatch() {
        let exact = LyricsService.scoreCandidate(
            candidateTitle: "星辰大海",
            candidateArtist: "黄霄雲",
            candidateDuration: 209,
            expectedTitle: "星辰大海",
            expectedArtist: "黄霄云",
            expectedDuration: 209,
            isSynced: true
        )
        let liveWrongDuration = LyricsService.scoreCandidate(
            candidateTitle: "星辰大海 (Live)",
            candidateArtist: "黄霄云",
            candidateDuration: 270,
            expectedTitle: "星辰大海",
            expectedArtist: "黄霄云",
            expectedDuration: 209,
            isSynced: true
        )
        XCTAssertGreaterThan(exact, 0.9)
        XCTAssertGreaterThan(exact, liveWrongDuration)
    }

    func testDetectPlaceholderArtworkURLCatchesPartialDuplicates() {
        let shared = URL(string: "https://i.scdn.co/image/playlist_cover")!
        var tracks: [Track] = []
        for i in 1...10 {
            tracks.append(Track(id: "sp:\(i)", title: "Song \(i)", artist: "A", artworkURL: URL(string: "https://i.scdn.co/image/unique_\(i)")))
        }
        for i in 11...25 {
            tracks.append(Track(id: "sp:\(i)", title: "Song \(i)", artist: "B", artworkURL: shared))
        }
        let detected = SpotifyService.detectPlaceholderArtworkURL(in: tracks, playlistArtworkURL: nil)
        XCTAssertEqual(detected, shared.absoluteString)
    }

    func testQQPTUICBResponseParsing() {
        let ok = PlatformQRLoginService.parseQQPTUICB("ptuiCB('0','0','https://graph.qq.com/jump?k=1','0','登录成功！','锦')")
        XCTAssertEqual(ok.code, "0")
        XCTAssertEqual(ok.redirectURL, "https://graph.qq.com/jump?k=1")
        XCTAssertEqual(ok.nickname, "锦")

        let scanned = PlatformQRLoginService.parseQQPTUICB("ptuiCB('67','0','','0','二维码认证中。','')")
        XCTAssertEqual(scanned.code, "67")

        let canceled = PlatformQRLoginService.parseQQPTUICB("ptuiCB('68','0','','0','已取消登录。','')")
        XCTAssertEqual(canceled.code, "68")

        let expired = PlatformQRLoginService.parseQQPTUICB("ptuiCB('65','0','','0','二维码已失效。','')")
        XCTAssertEqual(expired.code, "65")
    }

    func testNonOriginalCoverKeywordsRejectChineseCovers() {
        XCTAssertTrue(AudioService.isLikelyNonOriginal(candidateTitle: "哭笑不得 吉他弹唱翻唱", expectedTitle: "哭笑不得"))
        XCTAssertTrue(AudioService.isLikelyNonOriginal(candidateTitle: "哭笑不得（AI翻唱女声版）", expectedTitle: "哭笑不得"))
        XCTAssertTrue(AudioService.isLikelyNonOriginal(candidateTitle: "哭笑不得 翻奏", expectedTitle: "哭笑不得"))
        XCTAssertFalse(AudioService.isLikelyNonOriginal(candidateTitle: "哭笑不得 - 阿悄 官方原版", expectedTitle: "哭笑不得"))
    }

    func testPlaylistTrackHelperFilterAndSort() {
        let a = Track(id: "1", title: "Bravo", artist: "Zara", album: "Alpha", duration: 180)
        let b = Track(id: "2", title: "Alpha", artist: "Mike", album: "Beta", duration: 240)
        let c = Track(id: "3", title: "Charlie", artist: "Anna", album: "Gamma", duration: 120)
        let list = [a, b, c]

        XCTAssertEqual(PlaylistTrackHelper.filterAndSort(list, query: "mike", sort: .defaultOrder).map(\.id), ["2"])
        XCTAssertEqual(PlaylistTrackHelper.filterAndSort(list, query: "char", sort: .defaultOrder).map(\.id), ["3"])
        XCTAssertEqual(PlaylistTrackHelper.filterAndSort(list, query: "", sort: .title).map(\.id), ["2", "1", "3"])
        XCTAssertEqual(PlaylistTrackHelper.filterAndSort(list, query: "", sort: .artist).map(\.id), ["3", "2", "1"])
        XCTAssertEqual(PlaylistTrackHelper.filterAndSort(list, query: "", sort: .duration).map(\.id), ["2", "1", "3"])
    }

    func testIsLikelyNonOriginalAllowsNormalEnglishWordsAndBlocksTraditionalVariants() {
        XCTAssertFalse(AudioService.isLikelyNonOriginal(candidateTitle: "Alive - Sia (Official Audio)", expectedTitle: "Alive"))
        XCTAssertFalse(AudioService.isLikelyNonOriginal(candidateTitle: "Deliver Me", expectedTitle: "Deliver Me"))
        XCTAssertFalse(AudioService.isLikelyNonOriginal(candidateTitle: "Recovery - James Arthur", expectedTitle: "Recovery"))
        XCTAssertTrue(AudioService.isLikelyNonOriginal(candidateTitle: "晴天 (Live) 演唱會", expectedTitle: "晴天"))
        XCTAssertTrue(AudioService.isLikelyNonOriginal(candidateTitle: "晴天 純音樂 鋼琴版", expectedTitle: "晴天"))
        XCTAssertTrue(AudioService.isLikelyNonOriginal(candidateTitle: "晴天 翻彈教學", expectedTitle: "晴天"))
        XCTAssertTrue(AudioService.isLikelyNonOriginal(candidateTitle: "Alive (Remix)", expectedTitle: "Alive"))
    }

    func testLyricScoreRejectsSameTitleDifferentArtist() {
        let wrongArtist = LyricsService.scoreCandidate(
            candidateTitle: "晴天",
            candidateArtist: "路人甲",
            candidateDuration: 269,
            expectedTitle: "晴天",
            expectedArtist: "周杰伦",
            expectedDuration: 269,
            isSynced: true
        )
        let rightArtist = LyricsService.scoreCandidate(
            candidateTitle: "晴天",
            candidateArtist: "周杰伦",
            candidateDuration: 269,
            expectedTitle: "晴天",
            expectedArtist: "周杰伦",
            expectedDuration: 269,
            isSynced: true
        )
        XCTAssertLessThan(wrongArtist, 0.35)
        XCTAssertGreaterThan(rightArtist, 0.90)
    }

    func testLRCParserAppliesTrailingOffsetToEnhancedWords() {
        let lrc = """
        [00:10.00]<00:10.00>Hello <00:10.50>World
        [offset:+500]
        """
        let lines = LyricParser.parse(lrc)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].time, 10.5, accuracy: 0.01)
        XCTAssertEqual(lines[0].words.first?.startTime ?? 0, 10.5, accuracy: 0.01)
        XCTAssertEqual(lines[0].words.last?.startTime ?? 0, 11.0, accuracy: 0.01)
    }

    func testPinnedSourceStoreUnifiesTraditionalAndSimplifiedKeys() {
        let trad = Track(id: "t1", title: "說愛你", artist: "蔡依林")
        let simp = Track(id: "t2", title: "说爱你", artist: "蔡依林")
        XCTAssertEqual(PinnedSourceStore.trackKey(for: trad), PinnedSourceStore.trackKey(for: simp))
    }

    func testStableHashIsDeterministic() {
        let h1 = StableHash.hex("我的收藏歌单")
        let h2 = StableHash.hex("我的收藏歌单")
        let h3 = StableHash.hex("另一个歌单")
        XCTAssertEqual(h1, h2)
        XCTAssertNotEqual(h1, h3)
        XCTAssertEqual(h1.count, 16)
    }

    func testChartRankHistoryComputeDeltas() {
        XCTAssertTrue(ChartRankHistory.computeDeltas(currentIDs: ["a", "b"], previousIDs: nil).isEmpty)
        let deltas = ChartRankHistory.computeDeltas(
            currentIDs: ["b", "c", "a", "d"],
            previousIDs: ["a", "b", "c"]
        )
        XCTAssertEqual(deltas["b"], .up(1))
        XCTAssertEqual(deltas["c"], .up(1))
        XCTAssertEqual(deltas["a"], .down(2))
        XCTAssertEqual(deltas["d"], .new)
    }

    func testChartRankHistoryExactTitleDedupKeepsDistinctSubstrings() {
        let cards = [
            NativeHomePlaylistCard(id: "1", title: "热歌榜", subtitle: "", artworkURL: nil, tracks: []),
            NativeHomePlaylistCard(id: "2", title: "欧美热歌榜", subtitle: "", artworkURL: nil, tracks: []),
            NativeHomePlaylistCard(id: "3", title: "新歌榜", subtitle: "", artworkURL: nil, tracks: [])
        ]
        let filtered = ChartRankHistory.dedupedCards(cards, excludingTitles: ["热歌榜"])
        XCTAssertEqual(filtered.map(\.title), ["欧美热歌榜", "新歌榜"])
    }

    func testNonOriginalReasonCatchesBilibiliVocalStemAndSurroundUploads() {
        XCTAssertEqual(
            AudioService.nonOriginalReason(candidateTitle: "【HiRes无损-纯人声】【万妮达 Vinida】25°C", expectedTitle: "25°C"),
            "纯人声/干声"
        )
        XCTAssertEqual(
            AudioService.nonOriginalReason(candidateTitle: "[Hi-Res + 5.1声道] 25°C - 万妮达 | DTS/Dolby Atmos 杜比环绕全景声试音频", expectedTitle: "25°C"),
            "5.1/杜比试音"
        )
        XCTAssertEqual(
            AudioService.nonOriginalReason(candidateTitle: "Vinida Weng 万妮达 - 25°C (Dance Performance)", expectedTitle: "25°C"),
            "舞蹈/舞台"
        )
        XCTAssertNil(
            AudioService.nonOriginalReason(candidateTitle: "25°C - 万妮达 Vinida Weng 官方音源", expectedTitle: "25°C")
        )
    }

    func testLyricSyncDetectorFlagsDurationDriftAndCorruptYRC() {
        let sample = [
            LyricLine(index: 0, time: 12.0, text: "Line 1"),
            LyricLine(index: 1, time: 185.0, text: "Line 2")
        ]
        // Normal small difference or 15s fade-out/outro difference where all lyrics fit should NOT false-positive.
        let ok = LyricSyncDetector.analyze(lines: sample, audioDuration: 186, lyricSourceDuration: 185)
        XCTAssertFalse(ok.isSuspicious)
        let normalOutroDiff = LyricSyncDetector.analyze(lines: sample, audioDuration: 251, lyricSourceDuration: 266)
        XCTAssertFalse(normalOutroDiff.isSuspicious)

        // Large MV intro/outro (>20s longer) flags suspicious.
        let longDrift = LyricSyncDetector.analyze(lines: sample, audioDuration: 215, lyricSourceDuration: 186)
        XCTAssertTrue(longDrift.isSuspicious)
        XCTAssertEqual(longDrift.driftSeconds ?? 0, 29, accuracy: 0.1)

        // Severely shorter cut (>30s shorter) flags suspicious.
        let shortCut = LyricSyncDetector.analyze(lines: sample, audioDuration: 190, lyricSourceDuration: 230)
        XCTAssertTrue(shortCut.isSuspicious)

        // Lyrics ending past audio duration always flag suspicious.
        let tailOver = LyricSyncDetector.analyze(
            lines: [LyricLine(index: 0, time: 10, text: "A"), LyricLine(index: 1, time: 210, text: "B")],
            audioDuration: 180,
            lyricSourceDuration: nil
        )
        XCTAssertTrue(tailOver.isSuspicious)

        let badYRC = [
            LyricLine(index: 0, time: 0, text: "A"),
            LyricLine(index: 1, time: 0, text: "B")
        ]
        XCTAssertFalse(LyricSyncDetector.isValidSyncedLines(badYRC, expectedDuration: 180))
        XCTAssertTrue(LyricSyncDetector.isValidSyncedLines(sample, expectedDuration: 190))
    }

    func testArtistNormalizerResolvesCommonCpopRomanizedAliases() {
        XCTAssertEqual(ArtistNormalizer.normalizeSingle("A Qiao"), "阿悄")
        XCTAssertEqual(ArtistNormalizer.normalizeSingle("Ben Xi"), "本兮")
        XCTAssertEqual(ArtistNormalizer.normalizeSingle("Xu Liang"), "徐良")
        XCTAssertEqual(ArtistNormalizer.normalizeSingle("Ada Zhuang"), "庄心妍")
    }

    func testLyricMismatchedHeaderRejectsWrongSong() {
        let wrongLines = [
            LyricLine(index: 0, time: 0, text: "宇桐非 - 没有你我哪都不想去"),
            LyricLine(index: 1, time: 5, text: "歌词编辑: 李泽昊")
        ]
        XCTAssertTrue(LyricSyncDetector.isMismatchedHeader(wrongLines, expectedTitle: "淡淡的歌", expectedArtist: "许飞"))

        let matchingLines = [
            LyricLine(index: 0, time: 0, text: "许飞 - 淡淡的歌"),
            LyricLine(index: 1, time: 5, text: "作词: 某人")
        ]
        XCTAssertFalse(LyricSyncDetector.isMismatchedHeader(matchingLines, expectedTitle: "淡淡的歌", expectedArtist: "许飞"))

        let creditOnly = [
            LyricLine(index: 0, time: 0, text: "作词 - 某人"),
            LyricLine(index: 1, time: 5, text: "第一句歌词")
        ]
        XCTAssertFalse(LyricSyncDetector.isMismatchedHeader(creditOnly, expectedTitle: "淡淡的歌", expectedArtist: "许飞"))
    }

    func testSpotifyTrackIDExtractionHandlesAllPrefixes() {
        XCTAssertEqual(SpotifyService.extractSpotifyTrackID(from: "sp:4uLU6hMCjMI75M1A2tKUQC"), "4uLU6hMCjMI75M1A2tKUQC")
        XCTAssertEqual(SpotifyService.extractSpotifyTrackID(from: "sp:track:4uLU6hMCjMI75M1A2tKUQC"), "4uLU6hMCjMI75M1A2tKUQC")
        XCTAssertEqual(SpotifyService.extractSpotifyTrackID(from: "sp:spotify:track:4uLU6hMCjMI75M1A2tKUQC"), "4uLU6hMCjMI75M1A2tKUQC")
        XCTAssertEqual(SpotifyService.extractSpotifyTrackID(from: "spotify:track:4uLU6hMCjMI75M1A2tKUQC"), "4uLU6hMCjMI75M1A2tKUQC")
        XCTAssertNil(SpotifyService.extractSpotifyTrackID(from: "sp:embed_0_123456789012345"))
        XCTAssertNil(SpotifyService.extractSpotifyTrackID(from: "itunes:123456789"))
    }

    @MainActor
    func testSpotifyInAppPKCEAuthorizationURLUsesLoopbackAndS256() {
        XCTAssertTrue(SpotifyConfig.isConfigured)
        XCTAssertFalse(SpotifyConfig.clientID.isEmpty)
        let service = SpotifyService()
        guard let url = service.inAppPKCEAuthorizationURL(),
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = comps.queryItems else {
            return XCTFail("Expected valid in-app PKCE authorization URL")
        }
        let dict = Dictionary(uniqueKeysWithValues: items.compactMap { item -> (String, String)? in
            guard let v = item.value else { return nil }
            return (item.name, v)
        })
        XCTAssertEqual(comps.host, "accounts.spotify.com")
        XCTAssertEqual(dict["response_type"], "code")
        XCTAssertEqual(dict["redirect_uri"], SpotifyConfig.loopbackRedirectURI)
        XCTAssertEqual(dict["code_challenge_method"], "S256")
        XCTAssertFalse((dict["code_challenge"] ?? "").isEmpty)
        XCTAssertFalse((dict["state"] ?? "").isEmpty)
        XCTAssertTrue((dict["scope"] ?? "").contains("user-library-modify"))
    }

    func testSpotifyTokenResponseDecodesInvalidGrantError() throws {
        let json = #"{"error":"invalid_grant","error_description":"Refresh token revoked"}"#
        let decoded = try JSONDecoder().decode(SpotifyTokenResponse.self, from: Data(json.utf8))
        XCTAssertNil(decoded.accessToken)
        XCTAssertEqual(decoded.error, "invalid_grant")
        XCTAssertEqual(decoded.errorDescription, "Refresh token revoked")
    }

    func testCustomResolverTokenClearsLegacyPlaintextDefaults() {
        let key = CustomResolverConfig.tokenKey
        let previous = UserDefaults.standard.string(forKey: key)
        defer {
            KeychainStore.delete(forKey: key)
            if let previous {
                UserDefaults.standard.set(previous, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        UserDefaults.standard.set("legacy-secret-token", forKey: key)
        let migrated = CustomResolverConfig.apiToken
        XCTAssertEqual(migrated, "legacy-secret-token")
        XCTAssertNil(UserDefaults.standard.string(forKey: key), "Legacy plaintext token should be removed from UserDefaults after migration")

        CustomResolverConfig.apiToken = "  new-token-value  "
        XCTAssertNil(UserDefaults.standard.string(forKey: key), "Updated API token must never be written back to plaintext UserDefaults")
        CustomResolverConfig.apiToken = ""
        XCTAssertNil(UserDefaults.standard.string(forKey: key))
    }

    func testLyricsVersionTagsMatchSymmetrically() {
        let parsed = LyricsService.parseTitleAndTags("琵琶行 (English Ver.)")
        XCTAssertEqual(parsed.baseTitle, "琵琶行")
        XCTAssertTrue(parsed.tags.contains(.english))

        let englishMatch = LyricsService.scoreCandidate(
            candidateTitle: "琵琶行 (英文版)",
            candidateArtist: "奇然",
            candidateDuration: 240,
            expectedTitle: "琵琶行 (English Ver.)",
            expectedArtist: "奇然",
            expectedDuration: 240,
            isSynced: true
        )
        let originalMismatch = LyricsService.scoreCandidate(
            candidateTitle: "琵琶行",
            candidateArtist: "奇然",
            candidateDuration: 240,
            expectedTitle: "琵琶行 (English Ver.)",
            expectedArtist: "奇然",
            expectedDuration: 240,
            isSynced: true
        )
        let japaneseMismatch = LyricsService.scoreCandidate(
            candidateTitle: "琵琶行 (日文版)",
            candidateArtist: "奇然",
            candidateDuration: 240,
            expectedTitle: "琵琶行 (English Ver.)",
            expectedArtist: "奇然",
            expectedDuration: 240,
            isSynced: true
        )
        XCTAssertGreaterThan(englishMatch, originalMismatch)
        XCTAssertGreaterThan(originalMismatch, japaneseMismatch)

        let plainPrefersOriginal = LyricsService.scoreCandidate(
            candidateTitle: "琵琶行",
            candidateArtist: "奇然",
            candidateDuration: 240,
            expectedTitle: "琵琶行",
            expectedArtist: "奇然",
            expectedDuration: 240,
            isSynced: true
        )
        let plainPenalizesEnglish = LyricsService.scoreCandidate(
            candidateTitle: "琵琶行 (英文版)",
            candidateArtist: "奇然",
            candidateDuration: 240,
            expectedTitle: "琵琶行",
            expectedArtist: "奇然",
            expectedDuration: 240,
            isSynced: true
        )
        XCTAssertGreaterThan(plainPrefersOriginal, plainPenalizesEnglish)
    }

    func testMatchesAnyExpectedArtistHandlesCrossScriptAliases() {
        XCTAssertEqual(ArtistNormalizer.normalizeSingle("Fei Xu"), "许飞")
        XCTAssertTrue(
            RealAudioService.matchesAnyExpectedArtist(
                candidateTitle: "飞碟与大头",
                uploader: "许飞",
                expectedArtists: ["Fei Xu", "许飞"]
            )
        )
        XCTAssertFalse(
            RealAudioService.matchesAnyExpectedArtist(
                candidateTitle: "飞碟与大头",
                uploader: "路人翻唱",
                expectedArtists: ["Fei Xu", "许飞"]
            )
        )
    }

    func testYouTubeAuthRequiresLoginInfoAndBuildsMultiSchemeSAPISIDHash() {
        // Must never capture .google.com cookies as YouTube cookies (causes premature sheet dismissal & missing LOGIN_INFO).
        XCTAssertEqual(LoginPlatform.youtube.title, "YouTube Music")
        XCTAssertEqual(LoginPlatform.youtube.cookieDomains, ["youtube.com"])
        // YouTube Music ServiceLogin continue URL must route through /signin?action_handle_signin=true -> music.youtube.com so SetSID writes .youtube.com LOGIN_INFO.
        let ytLogin = LoginPlatform.youtube.loginURL.absoluteString
        XCTAssertTrue(ytLogin.contains("ltmpl=music"))
        XCTAssertTrue(ytLogin.contains("action_handle_signin"))
        XCTAssertTrue(ytLogin.contains("music.youtube.com"))
        XCTAssertTrue(ytLogin.contains("noapp%3D1"))

        // Premature .google.com-only cookie (missing LOGIN_INFO) must be flagged incomplete.
        let incomplete = "SAPISID=abc123; __Secure-1PSID=psid1"
        XCTAssertFalse(YouTubeAuthHelper.hasCompleteSession(in: incomplete))
        XCTAssertEqual(YouTubeAuthHelper.cookieAuthSummary(in: incomplete), "sapisid=1,login=0,psid=1")

        // Full .youtube.com cookie with LOGIN_INFO + SAPISID family keys.
        let full = "SAPISID=s0; __Secure-1PAPISID=s1; __Secure-3PAPISID=s3; LOGIN_INFO=AFmmF2sw; __Secure-1PSID=psid1"
        XCTAssertTrue(YouTubeAuthHelper.hasCompleteSession(in: full))
        XCTAssertEqual(YouTubeAuthHelper.cookieAuthSummary(in: full), "sapisid=1,login=1,psid=1")

        let headers = YouTubeAuthHelper.authHeaders(origin: "https://m.youtube.com", cookieHeader: full, timestamp: 1700000000)
        let auth = headers["Authorization"] ?? ""
        XCTAssertTrue(auth.contains("SAPISIDHASH 1700000000_"))
        XCTAssertTrue(auth.contains("SAPISID1PHASH 1700000000_"))
        XCTAssertTrue(auth.contains("SAPISID3PHASH 1700000000_"))
        XCTAssertEqual(headers["X-Goog-AuthUser"], "0")
        XCTAssertEqual(headers["Origin"], "https://m.youtube.com")
        XCTAssertEqual(headers["Referer"], "https://m.youtube.com/")
    }

    func testInnerTubeRejectionSurfacesAPIError() {
        let errJSON: [String: Any] = [
            "error": [
                "code": 401,
                "status": "UNAUTHENTICATED",
                "message": "Request had invalid authentication credentials."
            ]
        ]
        let summary = AudioService.summarizeInnerTubeRejection(from: errJSON)
        XCTAssertTrue(summary.contains("401"))
        XCTAssertTrue(summary.contains("UNAUTHENTICATED"))
    }

    // MARK: YouTube Music primary source & bidirectional pinyin matching

    func testDefaultAudioSourceOrderIsPureShellExtensionOnly() {
        XCTAssertEqual(AudioSourcePriorityStore.defaultOrder, [.audioExtension])
    }

    func testAllowYouTubeVideoFallbackDefaultsTrueAndPersists() {
        let key = "GlassMusic.youtubeAllowVideoFallback.v1"
        let original = UserDefaults.standard.object(forKey: key)
        defer {
            if let original {
                UserDefaults.standard.set(original, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertTrue(AudioSourcePriorityStore.allowYouTubeVideoFallback)
        AudioSourcePriorityStore.allowYouTubeVideoFallback = false
        XCTAssertFalse(AudioSourcePriorityStore.allowYouTubeVideoFallback)
        AudioSourcePriorityStore.allowYouTubeVideoFallback = true
        XCTAssertTrue(AudioSourcePriorityStore.allowYouTubeVideoFallback)
    }

    func testRegionFailureRecheckGateOnlyFiresInAutoOverseasAfterCooldown() {
        XCTAssertTrue(NetworkRegionDetector.shouldTriggerFailureRecheck(mode: .auto, detectedOverseas: true, elapsedSinceLastRecheck: 25))
        XCTAssertFalse(NetworkRegionDetector.shouldTriggerFailureRecheck(mode: .auto, detectedOverseas: true, elapsedSinceLastRecheck: 5))
        XCTAssertFalse(NetworkRegionDetector.shouldTriggerFailureRecheck(mode: .auto, detectedOverseas: false, elapsedSinceLastRecheck: 60))
        XCTAssertFalse(NetworkRegionDetector.shouldTriggerFailureRecheck(mode: .overseasEnabled, detectedOverseas: true, elapsedSinceLastRecheck: 60))
        XCTAssertFalse(NetworkRegionDetector.shouldTriggerFailureRecheck(mode: .mainlandOnly, detectedOverseas: true, elapsedSinceLastRecheck: 60))
    }

    func testArtistNormalizerBidirectionalPinyinAndReverseAlias() {
        let jayAliases = ArtistNormalizer.artistMatchAliases(for: "周杰伦").map { $0.lowercased() }
        XCTAssertTrue(jayAliases.contains("jay chou"))
        XCTAssertTrue(jayAliases.contains("zhou jielun") || jayAliases.contains("zhoujielun"))

        let maoAliases = ArtistNormalizer.artistMatchAliases(for: "毛不易").map { $0.lowercased() }
        XCTAssertTrue(maoAliases.contains("mao buyi"))
        XCTAssertTrue(maoAliases.contains("maobuyi"))

        let shanAliases = ArtistNormalizer.artistMatchAliases(for: "单依纯").map { $0.lowercased() }
        XCTAssertTrue(shanAliases.contains("shan yichun"))
    }

    func testRealAudioScoreMatchesChineseArtistAgainstYouTubePinyinTopic() {
        let maoScore = RealAudioService.score(
            candidateTitle: "消愁",
            uploader: "Mao Buyi - Topic",
            duration: 261,
            expectedTitle: "消愁",
            expectedArtist: "毛不易",
            expectedAlbum: "",
            expectedDuration: 260
        )
        XCTAssertGreaterThanOrEqual(maoScore, 0.85)
        XCTAssertTrue(RealAudioService.matchesExpectedArtist(candidateTitle: "消愁", uploader: "Mao Buyi - Topic", expectedArtist: "毛不易"))
        XCTAssertTrue(RealAudioService.matchesExpectedArtist(candidateTitle: "永不失联的爱", uploader: "Shan Yichun", expectedArtist: "单依纯"))

        // Short ASCII alias "Lay" must NOT falsely match unrelated words like "Play Music".
        XCTAssertFalse(RealAudioService.matchesExpectedArtist(candidateTitle: "Let's Play Music", uploader: "Play Channel", expectedArtist: "张艺兴"))
        XCTAssertTrue(RealAudioService.matchesExpectedArtist(candidateTitle: "Sheep", uploader: "Lay - Topic", expectedArtist: "张艺兴"))
    }

    func testParseYouTubeMusicSearchResultsExtractsOfficialSongsAndToleratesNulls() {
        let json: [String: Any] = [
            "contents": [
                "tabbedSearchResultsRenderer": [
                    "tabs": [[
                        "tabRenderer": [
                            "content": [
                                "sectionListRenderer": [
                                    "contents": [[
                                        "musicShelfRenderer": [
                                            "contents": [
                                                [
                                                    "musicResponsiveListItemRenderer": [
                                                        "playlistItemData": ["videoId": "ytmSong123"],
                                                        "flexColumns": [
                                                            [
                                                                "musicResponsiveListItemFlexColumnRenderer": [
                                                                    "text": ["runs": [["text": "消愁"]]]
                                                                ]
                                                            ],
                                                            [
                                                                "musicResponsiveListItemFlexColumnRenderer": [
                                                                    "text": [
                                                                        "runs": [
                                                                            ["text": "歌曲"],
                                                                            ["text": " • "],
                                                                            [
                                                                                "text": "Mao Buyi",
                                                                                "navigationEndpoint": [
                                                                                    "browseEndpoint": [
                                                                                        "browseEndpointContextSupportedConfigs": [
                                                                                            "browseEndpointContextMusicConfig": [
                                                                                                "pageType": "MUSIC_PAGE_TYPE_ARTIST"
                                                                                            ]
                                                                                        ]
                                                                                    ]
                                                                                ]
                                                                            ],
                                                                            ["text": " • "],
                                                                            ["text": "4:21"]
                                                                        ]
                                                                    ]
                                                                ]
                                                            ]
                                                        ]
                                                    ]
                                                ],
                                                [
                                                    "musicResponsiveListItemRenderer": [
                                                        "playlistItemData": ["videoId": NSNull()]
                                                    ]
                                                ]
                                            ]
                                        ]
                                    ]]
                                ]
                            ]
                        ]
                    ]]
                ]
            ]
        ]

        let track = Track(id: "t1", title: "消愁", artist: "毛不易", duration: 261)
        let results = AudioService.parseYouTubeMusicSearchResults(from: json, track: track, query: "消愁 毛不易")
        XCTAssertEqual(results.count, 1)
        let first = results[0]
        XCTAssertEqual(first.videoID, "ytmSong123")
        XCTAssertEqual(first.title, "消愁")
        XCTAssertEqual(first.artist, "Mao Buyi")
        XCTAssertEqual(first.duration, 261)
        XCTAssertTrue(first.isYouTubeMusicSong)
        XCTAssertEqual(first.source, .youtube)
        XCTAssertGreaterThanOrEqual(first.confidence, 0.85)
    }

    func testShouldSkipStreamProbeOnlyForWebKitVideoSrcAndLocal() {
        let dummyURL = URL(string: "https://rr1---sn-test.googlevideo.com/videoplayback")!
        let webVideoSrc = ResolvedAudio(
            url: dummyURL,
            source: .youtube,
            format: .aacMP4,
            providerDetail: "yt-webkit:video-src(aacMP4):abc123",
            headers: [:]
        )
        let webInitialFmt = ResolvedAudio(
            url: dummyURL,
            source: .youtube,
            format: .aacMP4,
            providerDetail: "yt-webkit:initial-fmt(aacMP4):abc123",
            headers: [:]
        )
        let innerTube = ResolvedAudio(
            url: dummyURL,
            source: .youtube,
            format: .aacMP4,
            providerDetail: "innertube:web_remix(aacMP4):abc123",
            headers: [:]
        )
        let bili = ResolvedAudio(
            url: dummyURL,
            source: .bilibili,
            format: .aacMP4,
            providerDetail: "bili:BV1xx411c7mD",
            headers: [:]
        )
        XCTAssertTrue(AudioService.shouldSkipStreamProbe(for: webVideoSrc))
        XCTAssertFalse(AudioService.shouldSkipStreamProbe(for: webInitialFmt))
        XCTAssertFalse(AudioService.shouldSkipStreamProbe(for: innerTube))
        XCTAssertFalse(AudioService.shouldSkipStreamProbe(for: bili))
    }

    func testResolvedAudioCarriesCandidateMetadataForSourcePickerHighlight() {
        let dummyURL = URL(string: "https://example.com/audio.m4a")!
        let base = ResolvedAudio(
            url: dummyURL,
            source: .youtube,
            format: .aacMP4,
            providerDetail: "yt-webkit:video-src(aacMP4):Z5qNTxRjIGQ",
            headers: [:]
        )
        let candidate = AudioService.AudioCandidate(
            id: "ytm:Z5qNTxRjIGQ",
            title: "Without You",
            artist: "高尔宣 OSN",
            duration: 185,
            source: .youtube,
            confidence: 0.95,
            videoID: "Z5qNTxRjIGQ",
            neteaseSongID: nil,
            isLikelyNonOriginal: false,
            isYouTubeMusicSong: true
        )
        let enriched = base.withCandidateMetadata(candidate)
        XCTAssertEqual(enriched.candidateID, "ytm:Z5qNTxRjIGQ")
        XCTAssertEqual(enriched.sourceTitle, "Without You")
        XCTAssertEqual(enriched.sourceArtist, "高尔宣 OSN")
        XCTAssertTrue(enriched.providerDetail.contains("Z5qNTxRjIGQ"))
    }

    func testYouTubeStreamCircuitBreakerStableSuccessThreshold() {
        XCTAssertGreaterThanOrEqual(YouTubeStreamCircuitBreaker.stableSuccessSeconds, 10)
        let breaker = YouTubeStreamCircuitBreaker()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        // 起播即断流：不调用 recordSuccess，连续 3 次失败才触发熔断
        XCTAssertFalse(breaker.recordFailure(now: t0))
        XCTAssertFalse(breaker.recordFailure(now: t0.addingTimeInterval(5)))
        XCTAssertTrue(breaker.recordFailure(now: t0.addingTimeInterval(10)))
    }

    func testYouTubeStreamCircuitBreakerTripsDemotesAndRecovers() {
        let breaker = YouTubeStreamCircuitBreaker()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // First two failures do not trip immediately
        XCTAssertFalse(breaker.recordFailure(now: t0))
        XCTAssertFalse(breaker.isDemoted(now: t0))
        XCTAssertFalse(breaker.recordFailure(now: t0.addingTimeInterval(10)))
        XCTAssertFalse(breaker.isDemoted(now: t0.addingTimeInterval(11)))

        // Third consecutive failure within 300s window trips 120s cooldown (tier 1)
        XCTAssertTrue(breaker.recordFailure(now: t0.addingTimeInterval(20)))
        XCTAssertEqual(breaker.currentCooldownSeconds, 120)
        XCTAssertTrue(breaker.isDemoted(now: t0.addingTimeInterval(21)))
        XCTAssertTrue(breaker.isDemoted(now: t0.addingTimeInterval(139)))
        XCTAssertFalse(breaker.isDemoted(now: t0.addingTimeInterval(141)))

        // Post-cooldown relapse escalates to 600s (tier 2) and then 1800s (tier 3)
        XCTAssertTrue(breaker.recordFailure(now: t0.addingTimeInterval(145)))
        XCTAssertEqual(breaker.currentCooldownSeconds, 600)
        XCTAssertTrue(breaker.isDemoted(now: t0.addingTimeInterval(740)))
        XCTAssertFalse(breaker.isDemoted(now: t0.addingTimeInterval(746)))

        XCTAssertTrue(breaker.recordFailure(now: t0.addingTimeInterval(750)))
        XCTAssertEqual(breaker.currentCooldownSeconds, 1800)
        XCTAssertTrue(breaker.isDemoted(now: t0.addingTimeInterval(2540)))
        XCTAssertFalse(breaker.isDemoted(now: t0.addingTimeInterval(2551)))

        // Demoted order moves YouTube right behind Bilibili while preserving fallback
        let baseOrder: [AudioService.ResolvedSource] = [.youtube, .bilibili, .netease]
        XCTAssertEqual(
            YouTubeStreamCircuitBreaker.effectiveSourceOrder(baseOrder, isDemoted: true),
            [.bilibili, .youtube, .netease]
        )
        XCTAssertEqual(
            YouTubeStreamCircuitBreaker.effectiveSourceOrder(baseOrder, isDemoted: false),
            baseOrder
        )

        // Success clears demotion and resets backoff tier immediately
        breaker.recordSuccess()
        XCTAssertEqual(breaker.currentCooldownSeconds, 120)
        XCTAssertFalse(breaker.isDemoted(now: t0.addingTimeInterval(30)))

        // Failure outside 300s window resets counter to 1 instead of tripping
        XCTAssertFalse(breaker.recordFailure(now: t0))
        XCTAssertFalse(breaker.recordFailure(now: t0.addingTimeInterval(10)))
        XCTAssertFalse(breaker.recordFailure(now: t0.addingTimeInterval(400)))
        XCTAssertFalse(breaker.isDemoted(now: t0.addingTimeInterval(401)))
    }

    func testSpotifyNativeHomeFeedMergingPreservesCachedShelvesOn429() {
        let cachedTrack = Track(id: "sp:1", title: "晴天", artist: "周杰伦")
        let cachedPlaylist = SpotifyPlaylist(id: "pl1", name: "Daily Mix 1")
        let cached = SpotifyNativeHomeFeed(
            sections: [],
            madeForYou: [cachedPlaylist],
            playlists: [cachedPlaylist],
            likedTracks: [cachedTrack],
            recentTracks: [cachedTrack]
        )
        let freshSection = SpotifyNativeHomeSection(id: "sec1", title: "为你推荐", items: [])
        let rateLimitedFresh = SpotifyNativeHomeFeed(sections: [freshSection])

        let merged = rateLimitedFresh.mergingEmptyShelves(from: cached)
        XCTAssertEqual(merged.sections.count, 1)
        XCTAssertEqual(merged.playlists.count, 1)
        XCTAssertEqual(merged.likedTracks.count, 1)
        XCTAssertEqual(merged.recentTracks.count, 1)
        XCTAssertEqual(merged.madeForYou.count, 1)
    }

    func testSpotifyPathfinderParseLibraryTracksMatchesSpotubeSchema() throws {
        let jsonStr = """
        {
          "data": {
            "me": {
              "library": {
                "tracks": {
                  "totalCount": 2,
                  "items": [
                    {
                      "addedAt": { "isoString": "2025-05-01T18:03:41Z" },
                      "track": {
                        "_uri": "spotify:track:7GVQS66ukm48XZVymA3ZUg",
                        "data": {
                          "name": "Midwest Indigo",
                          "duration": { "totalMilliseconds": 196266 },
                          "artists": {
                            "items": [{ "profile": { "name": "Twenty One Pilots" } }]
                          },
                          "albumOfTrack": {
                            "name": "Clancy",
                            "coverArt": {
                              "sources": [
                                { "width": 64, "url": "https://i.scdn.co/image/small" },
                                { "width": 300, "url": "https://i.scdn.co/image/med" }
                              ]
                            }
                          }
                        }
                      }
                    },
                    {
                      "track": {
                        "_uri": "spotify:track:badNullTrack",
                        "data": { "name": null }
                      }
                    }
                  ]
                }
              }
            }
          }
        }
        """
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(jsonStr.utf8)) as? [String: Any])
        let parsed = SpotifyPathfinder.parseLibraryTracksJSON(root)
        XCTAssertEqual(parsed.rawItemCount, 2)
        XCTAssertEqual(parsed.totalCount, 2)
        XCTAssertEqual(parsed.tracks.count, 1)
        XCTAssertEqual(parsed.tracks[0].id, "sp:7GVQS66ukm48XZVymA3ZUg")
        XCTAssertEqual(parsed.tracks[0].title, "Midwest Indigo")
        XCTAssertEqual(parsed.tracks[0].artist, "Twenty One Pilots")
        XCTAssertEqual(parsed.tracks[0].album, "Clancy")
        XCTAssertEqual(parsed.tracks[0].artworkURL?.absoluteString, "https://i.scdn.co/image/med")
        XCTAssertEqual(parsed.tracks[0].duration ?? 0, 196.266, accuracy: 0.01)
    }

    func testSpotifyPathfinderParseLibraryPlaylistsSkipsLikedPseudoPlaylist() throws {
        let jsonStr = """
        {
          "data": {
            "me": {
              "libraryV3": {
                "totalCount": 2,
                "items": [
                  {
                    "item": {
                      "_uri": "spotify:collection:tracks",
                      "data": { "name": "Liked Songs" }
                    }
                  },
                  {
                    "item": {
                      "_uri": "spotify:playlist:37i9dQZF1DXbYM3nMM0oPk",
                      "data": {
                        "name": "Daily Mix 1",
                        "description": "<b>Made for you</b>",
                        "images": {
                          "items": [{ "sources": [{ "width": 300, "url": "https://i.scdn.co/image/pl1" }] }]
                        },
                        "ownerV2": { "data": { "name": "Spotify" } }
                      }
                    }
                  }
                ]
              }
            }
          }
        }
        """
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(jsonStr.utf8)) as? [String: Any])
        let parsed = SpotifyPathfinder.parseLibraryPlaylistsJSON(root)
        XCTAssertEqual(parsed.rawItemCount, 2)
        XCTAssertEqual(parsed.playlists.count, 1)
        XCTAssertEqual(parsed.playlists[0].id, "37i9dQZF1DXbYM3nMM0oPk")
        XCTAssertEqual(parsed.playlists[0].name, "Daily Mix 1")
        XCTAssertEqual(parsed.playlists[0].description, "Made for you")
        XCTAssertEqual(parsed.playlists[0].artworkURL?.absoluteString, "https://i.scdn.co/image/pl1")
    }

    func testSpotifyPathfinderParseHomeAndCookieExtraction() throws {
        XCTAssertEqual(
            SpotifyPathfinder.extractCookieValue(named: "sp_t", from: "sp_dc=abc; sp_t=tok123; path=/"),
            "tok123"
        )
        let jsonStr = """
        {
          "data": {
            "home": {
              "sectionContainer": {
                "sections": {
                  "items": [
                    {
                      "uri": "spotify:section:shorts",
                      "data": { "__typename": "HomeShortsSectionData" },
                      "sectionItems": {
                        "items": [
                          {
                            "uri": "spotify:playlist:pl_short",
                            "content": {
                              "data": {
                                "uri": "spotify:playlist:pl_short",
                                "name": "Discover Weekly",
                                "images": { "items": [{ "sources": [{ "url": "https://i.scdn.co/image/dw" }] }] }
                              }
                            }
                          }
                        ]
                      }
                    }
                  ]
                }
              }
            }
          }
        }
        """
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(jsonStr.utf8)) as? [String: Any])
        let sections = SpotifyPathfinder.parseHomeJSON(root)
        XCTAssertEqual(sections.count, 1)
        XCTAssertTrue(sections[0].isShortcut)
        XCTAssertEqual(sections[0].items.first?.spotifyID, "pl_short")

        let f1 = SpotifyNativeHomeFeed(sections: sections, likedTracks: [])
        let f2 = SpotifyNativeHomeFeed(sections: sections, likedTracks: [Track(id: "sp:1", title: "A", artist: "B")])
        XCTAssertNotEqual(f1.contentSignature, f2.contentSignature)
    }

    // MARK: AMLL-TTML Word-Timed Lyrics & Candidate Extraction

    func testTTMLTimestampParsingSupportsAllStandardFormats() {
        XCTAssertEqual(LyricParser.parseTTMLTimestamp("01:02.500") ?? -1, 62.5, accuracy: 0.001)
        XCTAssertEqual(LyricParser.parseTTMLTimestamp("01:02:03.250") ?? -1, 3723.25, accuracy: 0.001)
        XCTAssertEqual(LyricParser.parseTTMLTimestamp("12.5s") ?? -1, 12.5, accuracy: 0.001)
        XCTAssertEqual(LyricParser.parseTTMLTimestamp("1250ms") ?? -1, 1.25, accuracy: 0.001)
        XCTAssertEqual(LyricParser.parseTTMLTimestamp("45.2") ?? -1, 45.2, accuracy: 0.001)
        XCTAssertNil(LyricParser.parseTTMLTimestamp("invalid"))
        XCTAssertNil(LyricParser.parseTTMLTimestamp(""))
    }

    func testTTMLParserExtractsWordTimingTranslationsAndEnglishSpaces() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
          <body>
            <div>
              <p begin="00:01.000" end="00:03.200">
                <span begin="00:01.000" end="00:01.800">Hello</span> <span begin="00:01.800" end="00:03.200">world</span>
                <span ttm:role="x-bg"><span begin="00:02.000" end="00:03.000">(oh)</span></span>
                <span ttm:role="x-translation">你好世界</span>
              </p>
              <p begin="00:04.000" end="00:06.000">
                <span begin="00:04.000" end="00:05.000">永远</span><span begin="00:05.000" end="00:06.000">闪耀</span>
              </p>
            </div>
          </body>
        </tt>
        """
        let lines = LyricParser.parseTTML(xml)
        XCTAssertEqual(lines.count, 2)

        XCTAssertEqual(lines[0].text, "Hello world")
        XCTAssertEqual(lines[0].translation, "你好世界")
        XCTAssertEqual(lines[0].words.count, 2)
        XCTAssertEqual(lines[0].words[0].text, "Hello ")
        XCTAssertEqual(lines[0].words[0].startTime, 1.0, accuracy: 0.001)
        XCTAssertEqual(lines[0].words[1].text, "world")
        XCTAssertEqual(lines[0].words[1].duration, 1.4, accuracy: 0.001)

        XCTAssertEqual(lines[1].text, "永远闪耀")
        XCTAssertEqual(lines[1].words.count, 2)
        XCTAssertEqual(lines[1].words[0].text, "永远")
        XCTAssertEqual(lines[1].words[1].text, "闪耀")
    }

    func testAMLLCandidateExtractionMapsNetEaseQQAndSpotifyIDs() {
        let ncmTrack = Track(id: "netease-186016", title: "晴天", artist: "周杰伦")
        let ncmCands = LyricsService.amllCandidates(for: ncmTrack)
        XCTAssertEqual(ncmCands.first?.folder, "ncm-lyrics")
        XCTAssertEqual(ncmCands.first?.id, "186016")

        let qqTrack = Track(id: "qq-0039MnYb0qxYhV", title: "晴天", artist: "周杰伦")
        let qqCands = LyricsService.amllCandidates(for: qqTrack)
        XCTAssertEqual(qqCands.first?.folder, "qq-lyrics")
        XCTAssertEqual(qqCands.first?.id, "0039MnYb0qxYhV")

        let spTrack = Track(id: "sp-local", title: "Blinding Lights", artist: "The Weeknd", spotifyID: "0VjIjW4GlUZAMYd2vXMi3b")
        let spCands = LyricsService.amllCandidates(for: spTrack)
        XCTAssertEqual(spCands.first?.folder, "spotify-lyrics")
        XCTAssertEqual(spCands.first?.id, "0VjIjW4GlUZAMYd2vXMi3b")
    }

    func testArtistNormalizerStripsParentheticalKanaAndMatchesAliases() {
        XCTAssertEqual(ArtistNormalizer.primaryArtist(from: "EGOIST (エゴイスト)"), "EGOIST")
        XCTAssertEqual(ArtistNormalizer.primaryArtist(from: "YOASOBI（ヨアソビ）"), "YOASOBI")
        XCTAssertEqual(ArtistNormalizer.primaryArtist(from: "周杰伦 (Jay Chou)"), "周杰伦")
        XCTAssertEqual(ArtistNormalizer.primaryArtist(from: "Jay Chou (周杰伦)"), "周杰伦")
        XCTAssertEqual(ArtistNormalizer.audioSearchQuery(title: "永远", artist: "EGOIST (エゴイスト)"), "永远 EGOIST")

        let aliases = ArtistNormalizer.artistMatchAliases(for: "EGOIST (エゴイスト)")
        XCTAssertTrue(aliases.contains("EGOIST"))
        XCTAssertTrue(aliases.contains("エゴイスト"))

        let score = RealAudioService.score(
            candidateTitle: "永遠",
            uploader: "EGOIST - Topic",
            duration: 280,
            expectedTitle: "永远",
            expectedArtist: "EGOIST (エゴイスト)",
            expectedAlbum: "",
            expectedDuration: 280
        )
        XCTAssertGreaterThanOrEqual(score, 0.70, "Parenthetical Kana artist alias should match EGOIST - Topic on YouTube")
    }

    func testYouTubeWebExtractorCookieHeaderFiltering() {
        let now = Date()
        let ytCookie = HTTPCookie(properties: [
            .domain: ".youtube.com",
            .path: "/",
            .name: "VISITOR_INFO1_LIVE",
            .value: "abc123",
            .expires: now.addingTimeInterval(3600),
        ])!
        let gvCookie = HTTPCookie(properties: [
            .domain: ".googlevideo.com",
            .path: "/",
            .name: "YSC",
            .value: "xyz789",
        ])!
        let expiredCookie = HTTPCookie(properties: [
            .domain: ".youtube.com",
            .path: "/",
            .name: "EXPIRED",
            .value: "old",
            .expires: now.addingTimeInterval(-60),
        ])!
        let unrelatedCookie = HTTPCookie(properties: [
            .domain: ".example.com",
            .path: "/",
            .name: "OTHER",
            .value: "nope",
        ])!

        let gvHeader = YouTubeWebExtractor.buildCookieHeader(
            from: [ytCookie, gvCookie, expiredCookie, unrelatedCookie],
            for: "rr2---sn-oguelnle.googlevideo.com",
            now: now
        )
        XCTAssertNotNil(gvHeader)
        // Cross-site youtube.com cookies must NOT be forwarded to googlevideo.com CDN hosts
        XCTAssertFalse(gvHeader!.contains("VISITOR_INFO1_LIVE="))
        XCTAssertTrue(gvHeader!.contains("YSC=xyz789"))
        XCTAssertFalse(gvHeader!.contains("EXPIRED="))
        XCTAssertFalse(gvHeader!.contains("OTHER="))

        let ytHeader = YouTubeWebExtractor.buildCookieHeader(
            from: [ytCookie, gvCookie, expiredCookie, unrelatedCookie],
            for: "m.youtube.com",
            now: now
        )
        XCTAssertNotNil(ytHeader)
        XCTAssertTrue(ytHeader!.contains("VISITOR_INFO1_LIVE=abc123"))
        XCTAssertFalse(ytHeader!.contains("YSC="))
        XCTAssertFalse(ytHeader!.contains("EXPIRED="))
        XCTAssertFalse(ytHeader!.contains("OTHER="))
    }

    func testYouTubePrewarmReuseAvoidsStaleSocketsAfter60Seconds() {
        XCTAssertTrue(AudioPlayerManager.shouldReusePrewarmedPlayerItem(source: .youtube, age: 15))
        XCTAssertTrue(AudioPlayerManager.shouldReusePrewarmedPlayerItem(source: .youtube, age: 59))
        XCTAssertFalse(AudioPlayerManager.shouldReusePrewarmedPlayerItem(source: .youtube, age: 60))
        XCTAssertFalse(AudioPlayerManager.shouldReusePrewarmedPlayerItem(source: .youtube, age: 240))
        XCTAssertTrue(AudioPlayerManager.shouldReusePrewarmedPlayerItem(source: .bilibili, age: 240))
        XCTAssertFalse(AudioPlayerManager.shouldReusePrewarmedPlayerItem(source: .bilibili, age: 16 * 60))
    }

    func testYouTubePureAudioExponentialBackoff() {
        XCTAssertEqual(AudioService.pureAudioFastPathCooldownSeconds(consecutiveTrips: 1), 600)
        XCTAssertEqual(AudioService.pureAudioFastPathCooldownSeconds(consecutiveTrips: 2), 1800)
        XCTAssertEqual(AudioService.pureAudioFastPathCooldownSeconds(consecutiveTrips: 3), 3600)
        XCTAssertEqual(AudioService.pureAudioFastPathCooldownSeconds(consecutiveTrips: 4), 7200)

        XCTAssertEqual(YouTubeWebExtractor.pureAudioStageCooldownSeconds(consecutiveFailures: 1), 600)
        XCTAssertEqual(YouTubeWebExtractor.pureAudioStageCooldownSeconds(consecutiveFailures: 2), 1800)
        XCTAssertEqual(YouTubeWebExtractor.pureAudioStageCooldownSeconds(consecutiveFailures: 3), 3600)
        XCTAssertEqual(YouTubeWebExtractor.pureAudioStageCooldownSeconds(consecutiveFailures: 5), 7200)
    }

    func testNetworkRegionRecheckIgnoresBusinessNoCandidateFailures() {
        XCTAssertFalse(
            NetworkRegionDetector.shouldTriggerFailureRecheck(
                mode: .auto,
                detectedOverseas: true,
                elapsedSinceLastRecheck: 120,
                reason: "YouTube 搜索无可用候选"
            )
        )
        XCTAssertTrue(
            NetworkRegionDetector.shouldTriggerFailureRecheck(
                mode: .auto,
                detectedOverseas: true,
                elapsedSinceLastRecheck: 120,
                reason: "网络连接已中断。 [NSURLErrorDomain:-1005]"
            )
        )
    }

    func testBilibiliFallbackSearchQueriesCleanParenthesesMixedScriptsAndDashes() {
        XCTAssertEqual(BilibiliAudioResolver.cleanArtistForFallbackSearch("EGOIST (エゴイスト)"), "EGOIST")
        XCTAssertEqual(BilibiliAudioResolver.cleanArtistForFallbackSearch("Nicholas Teo张栋梁"), "张栋梁")

        let egoistQueries = BilibiliAudioResolver.fallbackSearchQueries(
            title: "永远",
            artist: "EGOIST (エゴイスト)",
            primaryQuery: "永远 EGOIST (エゴイスト)"
        )
        XCTAssertTrue(egoistQueries.contains("永远 EGOIST"))

        let teoQueries = BilibiliAudioResolver.fallbackSearchQueries(
            title: "当你孤单你会想起谁",
            artist: "Nicholas Teo张栋梁",
            primaryQuery: "当你孤单你会想起谁 Nicholas Teo张栋梁"
        )
        XCTAssertTrue(teoQueries.contains("当你孤单你会想起谁 张栋梁"))

        let remixQueries = BilibiliAudioResolver.fallbackSearchQueries(
            title: "Cubi/Fi9江澈/Younglife-病变Remix (阮豆/Cy Remix)",
            artist: "阮豆",
            primaryQuery: "Cubi/Fi9江澈/Younglife-病变Remix (阮豆/Cy Remix) 阮豆"
        )
        XCTAssertTrue(remixQueries.contains("病变Remix 阮豆"))
    }

    func testSpotifyWebAPI429BackoffAppliesStreakFloorEvenWithShortRetryAfter() {
        XCTAssertEqual(SpotifyService.webAPIRateLimitBackoffSeconds(headerSeconds: 30, consecutiveStreak: 0), 60)
        XCTAssertEqual(SpotifyService.webAPIRateLimitBackoffSeconds(headerSeconds: 30, consecutiveStreak: 1), 120)
        XCTAssertEqual(SpotifyService.webAPIRateLimitBackoffSeconds(headerSeconds: 33, consecutiveStreak: 2), 240)
        XCTAssertEqual(SpotifyService.webAPIRateLimitBackoffSeconds(headerSeconds: 39, consecutiveStreak: 3), 480)
        XCTAssertEqual(SpotifyService.webAPIRateLimitBackoffSeconds(headerSeconds: 21, consecutiveStreak: 4), 900)
        XCTAssertEqual(SpotifyService.webAPIRateLimitBackoffSeconds(headerSeconds: 700, consecutiveStreak: 1), 700)
    }

    func testFullPlayerResolvedCanvasSizePreventsZoomClumpCollapse() {
        let fallback = CGSize(width: 402, height: 874)
        // Simulated shrunken zoom-transition first frame (mini-player clump)
        let collapsed = FullPlayerView.resolvedCanvasSize(
            geometrySize: CGSize(width: 180, height: 64),
            fallbackBounds: fallback
        )
        XCTAssertEqual(collapsed, fallback)

        // Normal full-screen geometry passes through unchanged
        let full = CGSize(width: 430, height: 932)
        XCTAssertEqual(
            FullPlayerView.resolvedCanvasSize(geometrySize: full, fallbackBounds: fallback),
            full
        )

        // Compact iPhone landscape (height 393 < 440) must NOT be forced back to 844pt tall!
        let phoneLandscape = CGSize(width: 852, height: 393)
        XCTAssertEqual(
            FullPlayerView.resolvedCanvasSize(geometrySize: phoneLandscape, fallbackBounds: phoneLandscape),
            phoneLandscape
        )

        let compactMetrics = FullPlayerView.landscapeLayoutMetrics(
            for: phoneLandscape,
            safeTop: 0,
            safeBottom: 21,
            safeLeading: 59,
            safeTrailing: 59
        )
        XCTAssertTrue(compactMetrics.isCompactHeight)
        XCTAssertLessThanOrEqual(compactMetrics.artworkSize, 120)

        let ipadLandscape = CGSize(width: 1194, height: 834)
        let ipadMetrics = FullPlayerView.landscapeLayoutMetrics(
            for: ipadLandscape,
            safeTop: 24,
            safeBottom: 20,
            safeLeading: 0,
            safeTrailing: 0
        )
        XCTAssertFalse(ipadMetrics.isCompactHeight)
        XCTAssertGreaterThanOrEqual(ipadMetrics.artworkSize, 160)
    }

    func testLyricsDepthOfFieldBlurRadiusMatchesAppleMusicCurve() {
        // Active line stays razor sharp
        XCTAssertEqual(AppleMusicLyricRow.blurRadius(isSynced: true, isCurrent: true, isUserScrolling: false, distance: 0), 0)
        // Upcoming lines stay gently legible for look-ahead
        XCTAssertEqual(AppleMusicLyricRow.blurRadius(isSynced: true, isCurrent: false, isUserScrolling: false, distance: 1, isPast: false), 0.8, accuracy: 0.01)
        XCTAssertEqual(AppleMusicLyricRow.blurRadius(isSynced: true, isCurrent: false, isUserScrolling: false, distance: 2, isPast: false), 1.6, accuracy: 0.01)
        XCTAssertEqual(AppleMusicLyricRow.blurRadius(isSynced: true, isCurrent: false, isUserScrolling: false, distance: 3, isPast: false), 2.4, accuracy: 0.01)
        XCTAssertEqual(AppleMusicLyricRow.blurRadius(isSynced: true, isCurrent: false, isUserScrolling: false, distance: 5, isPast: false), 3.2, accuracy: 0.01)
        // Already-sung past lines recede more noticeably into soft depth blur
        XCTAssertEqual(AppleMusicLyricRow.blurRadius(isSynced: true, isCurrent: false, isUserScrolling: false, distance: 1, isPast: true), 1.8, accuracy: 0.01)
        XCTAssertEqual(AppleMusicLyricRow.blurRadius(isSynced: true, isCurrent: false, isUserScrolling: false, distance: 2, isPast: true), 3.0, accuracy: 0.01)
        XCTAssertEqual(AppleMusicLyricRow.blurRadius(isSynced: true, isCurrent: false, isUserScrolling: false, distance: 4, isPast: true), 4.0, accuracy: 0.01)
        // Scrolling or unsynced lyrics must immediately clear all blur
        XCTAssertEqual(AppleMusicLyricRow.blurRadius(isSynced: true, isCurrent: false, isUserScrolling: true, distance: 3, isPast: true), 0)
        XCTAssertEqual(AppleMusicLyricRow.blurRadius(isSynced: false, isCurrent: false, isUserScrolling: false, distance: 3, isPast: false), 0)
    }

    func testMusicHapticsNormalizeISRC() {
        XCTAssertEqual(MusicHapticsEngine.normalizeISRC("us-ug1-19-01472"), "USUG11901472")
        XCTAssertEqual(MusicHapticsEngine.normalizeISRC("  CNZ122300123 "), "CNZ122300123")
        XCTAssertNil(MusicHapticsEngine.normalizeISRC(nil))
        XCTAssertNil(MusicHapticsEngine.normalizeISRC(""))
        XCTAssertNil(MusicHapticsEngine.normalizeISRC("INVALID"))
        XCTAssertNil(MusicHapticsEngine.normalizeISRC("123456789012"))
    }

    func testExtractYouTubeVideoIDFromProviderDetail() {
        XCTAssertEqual(
            AudioService.extractYouTubeVideoID(from: "yt-webkit:video-src(aacMP4):mpZwx5YJY-M"),
            "mpZwx5YJY-M"
        )
        XCTAssertEqual(
            AudioService.extractYouTubeVideoID(from: "yt-pure:ios_music:IVZxj28GPIY"),
            "IVZxj28GPIY"
        )
        XCTAssertNil(AudioService.extractYouTubeVideoID(from: "bili:BV13epxzvEAf"))
        XCTAssertNil(AudioService.extractYouTubeVideoID(from: "yt-webkit:invalid"))
        XCTAssertNil(AudioService.extractYouTubeVideoID(from: ""))
    }

    func testTransientRetryActionReResolvesHotYouTubeStreamsOnly() {
        XCTAssertEqual(
            AudioPlayerManager.transientRetryAction(source: .youtube, wasPrewarmed: false),
            .reResolveFreshStream
        )
        XCTAssertEqual(
            AudioPlayerManager.transientRetryAction(source: .youtube, wasPrewarmed: true),
            .reuseURLFreshConnection
        )
        XCTAssertEqual(
            AudioPlayerManager.transientRetryAction(source: .bilibili, wasPrewarmed: false),
            .reuseURLFreshConnection
        )
    }

    func testLyricsManualSearchRankingSurfacesTitleMatchesAboveSameArtistMismatches() {
        let dummyLine = [LyricLine(index: 0, time: 1.0, text: "test")]
        let wrongSameArtist = LyricsSearchOption(
            id: "ne:1", title: "长岛的海", artist: "火晚晴",
            sourceName: "网易云 同步", lines: dummyLine, isSynced: true, hasTranslation: false, duration: 200
        )
        let exactQQHit = LyricsSearchOption(
            id: "qq:2", title: "里斯本", artist: "火晚晴",
            sourceName: "QQ音乐 同步", lines: dummyLine, isSynced: true, hasTranslation: false, duration: 200
        )
        let ranked = LyricsService.rankSearchOptions([wrongSameArtist, exactQQHit], query: "里斯本 火晚晴")
        XCTAssertEqual(ranked.first?.id, "qq:2")
    }

    func testDecodeQQMusicLyricFieldHandlesBase64AndHTMLEntities() {
        let plain = "[00:01.00]Hello &amp; World"
        XCTAssertEqual(LyricsService.decodeQQMusicLyricField(plain), "[00:01.00]Hello & World")
        let b64 = Data("[00:02.00]里斯本的夜".utf8).base64EncodedString()
        XCTAssertEqual(LyricsService.decodeQQMusicLyricField(b64), "[00:02.00]里斯本的夜")
    }

    func testMarqueeTextScrollDecision() {
        XCTAssertFalse(MarqueeText.shouldScroll(textWidth: 120, containerWidth: 200))
        XCTAssertFalse(MarqueeText.shouldScroll(textWidth: 201, containerWidth: 200))
        XCTAssertTrue(MarqueeText.shouldScroll(textWidth: 240, containerWidth: 200))
        XCTAssertFalse(MarqueeText.shouldScroll(textWidth: 0, containerWidth: 200))
    }

    func testMotionCoverExtractVideoURLFromAppleMusicHTML() {
        let html = #"<script>{"url":"https://mvod.itunes.apple.com/itunes-assets/HLSVideo221/v4/aa/bb/cc/P123456_default.m3u8"}</script>"#
        let extracted = MotionCoverService.extractMotionVideoURL(from: html)
        XCTAssertEqual(
            extracted?.absoluteString,
            "https://mvod.itunes.apple.com/itunes-assets/HLSVideo221/v4/aa/bb/cc/P123456_default.m3u8"
        )
        XCTAssertNil(MotionCoverService.extractMotionVideoURL(from: "<html><body>no video</body></html>"))
    }

    func testSearchEngineRouterSplitsOverseasSpotifyAndMainlandAppleMusicCN() {
        XCTAssertEqual(SearchEngineRouter.preferredEngine(isOverseas: true), .spotify)
        XCTAssertEqual(SearchEngineRouter.preferredEngine(isOverseas: false), .appleMusicCN)

        XCTAssertEqual(SearchEngineRouter.effectiveEngine(isOverseas: true, isSpotifySignedIn: true), .spotify)
        XCTAssertEqual(SearchEngineRouter.effectiveEngine(isOverseas: true, isSpotifySignedIn: false), .appleMusicCN)
        XCTAssertEqual(SearchEngineRouter.effectiveEngine(isOverseas: false, isSpotifySignedIn: true), .appleMusicCN)
        XCTAssertEqual(SearchEngineRouter.effectiveEngine(isOverseas: false, isSpotifySignedIn: false), .appleMusicCN)
    }

    func testYouTubeMusicHomeShelvesParserExtractsListenAgainQuickPicksAndCustomShelves() {
        let sample: [String: Any] = [
            "contents": [
                [
                    "musicCarouselShelfRenderer": [
                        "header": [
                            "musicCarouselShelfBasicHeaderRenderer": [
                                "title": ["runs": [["text": "再次聆听"]]]
                            ]
                        ],
                        "contents": [
                            [
                                "musicResponsiveListItemRenderer": [
                                    "playlistItemData": ["videoId": "vid_listen_1"],
                                    "flexColumns": [
                                        ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "稻香"]]]]],
                                        ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "周杰伦"]]]]]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ],
                [
                    "musicCarouselShelfRenderer": [
                        "header": [
                            "musicCarouselShelfBasicHeaderRenderer": [
                                "title": ["runs": [["text": "Quick picks"]]]
                            ]
                        ],
                        "contents": [
                            [
                                "musicResponsiveListItemRenderer": [
                                    "playlistItemData": ["videoId": "vid_pick_1"],
                                    "flexColumns": [
                                        ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "晴天"]]]]],
                                        ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "周杰伦"]]]]]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ],
                [
                    "musicCarouselShelfRenderer": [
                        "header": [
                            "musicCarouselShelfBasicHeaderRenderer": [
                                "title": ["runs": [["text": "为你打造的合辑"]]]
                            ]
                        ],
                        "contents": [
                            [
                                "musicResponsiveListItemRenderer": [
                                    "playlistItemData": ["videoId": "vid_mix_1"],
                                    "flexColumns": [
                                        ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "七里香"]]]]],
                                        ["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "周杰伦"]]]]]
                                    ]
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let parsed = YouTubeSyncPlugin.parseMusicHomeShelves(from: sample)
        XCTAssertEqual(parsed.listenAgain.map(\.id), ["yt:vid_listen_1"])
        XCTAssertEqual(parsed.quickPicks.map(\.id), ["yt:vid_pick_1"])
        XCTAssertEqual(parsed.shelves.count, 1)
        XCTAssertEqual(parsed.shelves.first?.title, "为你打造的合辑")
        XCTAssertEqual(parsed.shelves.first?.cards.first?.tracks.map(\.id), ["yt:vid_mix_1"])
    }

    func testBilibiliFallbackSearchExtractsTitleBeforeDashVariantSuffix() {
        let q1 = BilibiliAudioResolver.fallbackSearchQueries(
            title: "为你心动 - 加速版",
            artist: "Zyboy忠宇 / 芬芬",
            primaryQuery: "为你心动 - 加速版 Zyboy忠宇"
        )
        XCTAssertTrue(q1.contains("为你心动 忠宇") || q1.contains("为你心动 Zyboy忠宇"))
        XCTAssertFalse(q1.contains("加速版"))

        let q2 = BilibiliAudioResolver.fallbackSearchQueries(
            title: "Hours - 氛围版",
            artist: "DLSS",
            primaryQuery: "Hours - 氛围版 DLSS"
        )
        XCTAssertTrue(q2.contains("Hours DLSS"))
        XCTAssertFalse(q2.contains("氛围版"))
    }

    func testKuwoParseSearchAndPlayURLWithTrialFiltering() throws {
        let searchJSON = """
        {
          "abslist": [
            {
              "MUSICRID": "MUSIC_459647649",
              "SONGNAME": "I&apos;ll wait for you",
              "ARTIST": "菲菲公主&amp;陆绮菲",
              "DURATION": "119"
            }
          ]
        }
        """
        let items = KuwoAudioResolver.parseSearchResponse(from: Data(searchJSON.utf8))
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].rid, "459647649")
        XCTAssertEqual(items[0].title, "I'll wait for you")
        XCTAssertEqual(items[0].artist, "菲菲公主 / 陆绮菲")
        XCTAssertEqual(items[0].duration, 119)

        let fullJSON = """
        {"code":200,"data":{"bitrate":320,"duration":119,"format":"mp3","url":"http://kw-er.kuwo.cn/test.mp3"}}
        """
        let fullInfo = try XCTUnwrap(KuwoAudioResolver.parsePlayURLResponse(from: Data(fullJSON.utf8)))
        XCTAssertTrue(KuwoAudioResolver.isValidFullTrack(fullInfo, expectedDuration: 120))

        let placeholderJSON = """
        {"code":200,"data":{"bitrate":1,"duration":6,"format":"mp3","url":"http://kw-er.kuwo.cn/trial.mp3"}}
        """
        let placeholderInfo = try XCTUnwrap(KuwoAudioResolver.parsePlayURLResponse(from: Data(placeholderJSON.utf8)))
        XCTAssertFalse(KuwoAudioResolver.isValidFullTrack(placeholderInfo, expectedDuration: 200))

        let snippetInfo = KuwoAudioResolver.PlayURLInfo(
            url: URL(string: "https://kw-er.kuwo.cn/snippet.mp3")!,
            bitrate: 128,
            duration: 30
        )
        XCTAssertFalse(KuwoAudioResolver.isValidFullTrack(snippetInfo, expectedDuration: 180))
    }

    func testRecommendedAudioExtensionsPreferBilibiliAndKuwo() {
        XCTAssertEqual(GlassExtensionAudioRegistry.nativeEngineMap["glassmusic-audio-kuwo"], .kuwo)
        XCTAssertEqual(
            GlassExtensionManager.recommendedAudioExtensionIDs,
            ["glassmusic-audio-bilibili", "glassmusic-audio-kuwo"]
        )
    }
}
