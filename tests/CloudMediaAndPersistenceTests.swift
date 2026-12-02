import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Metal
import Network
import QuartzCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import GlassMPV

final class CloudMediaAndPersistenceTests: XCTestCase {
    func testQuarkDriveClientParsersAndStreamSelection() throws {
        let listJSON = Data((
            "{\"code\":0,\"message\":\"ok\",\"data\":{\"list\":["
            + "{\"fid\":\"dir1\",\"file_name\":\"动画番剧\",\"dir\":true,\"file_type\":0},"
            + "{\"fid\":\"f1\",\"file_name\":\"TomAndJerry_4K.mp4\",\"dir\":false,\"size\":419430400,\"video_max_resolution\":\"4k\"},"
            + "{\"fid\":\"f2\",\"file_name\":\"Movie.mkv\",\"dir\":false,\"size\":2147483648},"
            + "{\"fid\":\"f3\",\"file_name\":\"readme.txt\",\"dir\":false,\"size\":120}"
            + "]}}"
        ).utf8)

        let parsed = try QuarkDriveClient.parseFileListJSON(listJSON)
        XCTAssertEqual(parsed.count, 4)
        XCTAssertTrue(parsed[0].isDirectory)
        XCTAssertEqual(parsed[0].name, "动画番剧")
        let movieItem = try XCTUnwrap(parsed.first(where: { $0.name == "Movie.mkv" }))
        let mp4Item = try XCTUnwrap(parsed.first(where: { $0.name == "TomAndJerry_4K.mp4" }))
        let txtItem = try XCTUnwrap(parsed.first(where: { $0.name == "readme.txt" }))
        XCTAssertTrue(txtItem.isSubtitle)

        let dlJSON = Data("{\"code\":0,\"data\":[{\"download_url\":\"https://cdn.example.com/file.mp4\"}]}".utf8)
        let dlURL = try QuarkDriveClient.parseDownloadURLJSON(dlJSON)
        XCTAssertEqual(dlURL.absoluteString, "https://cdn.example.com/file.mp4")

        let playJSON = Data((
            "{\"code\":0,\"data\":{\"video_list\":["
            + "{\"resolution\":\"normal\",\"video_info\":{\"url\":\"https://cdn.example.com/720p.m3u8\"}},"
            + "{\"resolution\":\"4k\",\"video_info\":{\"url\":\"https://cdn.example.com/4k.m3u8\"}},"
            + "{\"resolution\":\"high\",\"video_info\":{\"url\":\"https://cdn.example.com/1080p.m3u8\"}}"
            + "]}}"
        ).utf8)
        let headers = QuarkDriveClient.requestHeaders(cookie: "__pus=abc")
        XCTAssertEqual(headers["Referer"], "https://pan.quark.cn/")
        let variants = QuarkDriveClient.parsePlayVariantsJSON(playJSON, headers: headers)
        XCTAssertEqual(variants.map(\.label), ["夸克 4K", "夸克 1080P", "夸克 720P"])

        let mp4Stream = try QuarkDriveClient.selectBestStream(
            item: mp4Item,
            downloadURL: dlURL,
            cloudVariants: variants,
            headers: headers,
            preferTranscode: false
        )
        XCTAssertEqual(mp4Stream.url, dlURL)
        XCTAssertEqual(mp4Stream.qualityLabel, "原画直链")
        XCTAssertFalse(mp4Stream.isHLS)
        XCTAssertEqual(mp4Stream.alternatives.count, 4)

        let mkvStream = try QuarkDriveClient.selectBestStream(
            item: movieItem,
            downloadURL: dlURL,
            cloudVariants: variants,
            headers: headers,
            preferTranscode: false
        )
        if PlaybackBackendRouter.isFFmpegKitAvailable {
            XCTAssertEqual(mkvStream.qualityLabel, "原画直链")
            XCTAssertFalse(mkvStream.isHLS)
        } else {
            XCTAssertEqual(mkvStream.qualityLabel, "夸克 4K")
            XCTAssertTrue(mkvStream.isHLS)
        }

        let mkvTranscodeStream = try QuarkDriveClient.selectBestStream(
            item: parsed[1],
            downloadURL: dlURL,
            cloudVariants: variants,
            headers: headers,
            preferTranscode: true
        )
        XCTAssertEqual(mkvTranscodeStream.qualityLabel, "夸克 4K")
        XCTAssertTrue(mkvTranscodeStream.isHLS)
    }
    func testEmbyClientParsersAndStreamBuilders() throws {
        let baseURL = try XCTUnwrap(EmbyClient.normalizedBaseURL("http://192.168.1.20:8096/emby/"))
        XCTAssertEqual(baseURL.absoluteString, "http://192.168.1.20:8096")

        let authJSON = Data("{\"AccessToken\":\"tok123\",\"User\":{\"Id\":\"u456\",\"Name\":\"LivingRoom\"}}".utf8)
        let auth = try EmbyClient.parseAuthJSON(authJSON)
        XCTAssertEqual(auth.userId, "u456")
        XCTAssertEqual(auth.accessToken, "tok123")

        let itemsJSON = Data((
            "{\"Items\":["
            + "{\"Id\":\"dir1\",\"Name\":\"电影库\",\"Type\":\"CollectionFolder\",\"IsFolder\":true},"
            + "{\"Id\":\"mov1\",\"Name\":\"测试电影\",\"Type\":\"Movie\",\"IsFolder\":false,\"MediaType\":\"Video\",\"Container\":\"mkv\",\"RunTimeTicks\":1200000000,\"MediaSources\":[{\"Id\":\"ms99\",\"Container\":\"mkv\",\"Size\":1073741824}]},"
            + "{\"Id\":\"mov2\",\"Name\":\"原生MP4\",\"Type\":\"Movie\",\"IsFolder\":false,\"MediaType\":\"Video\",\"Container\":\"mp4\",\"RunTimeTicks\":600000000,\"MediaSources\":[{\"Id\":\"ms100\",\"Container\":\"mp4\"}]}"
            + "]}"
        ).utf8)

        let items = try EmbyClient.parseItemsJSON(itemsJSON, baseURL: baseURL, token: auth.accessToken)
        XCTAssertEqual(items.count, 3)
        XCTAssertTrue(items[0].isDirectory)
        XCTAssertEqual(items[1].mediaSourceId, "ms99")
        XCTAssertEqual(items[1].durationSeconds ?? 0, 120.0, accuracy: 0.1)

        let mkvStream = try EmbyClient.buildPlaybackStream(item: items[1], baseURL: baseURL, token: auth.accessToken)
        XCTAssertTrue(mkvStream.isHLS)
        XCTAssertTrue(mkvStream.url.absoluteString.contains("master.m3u8"))
        XCTAssertEqual(mkvStream.alternatives.count, 2)

        let mp4Stream = try EmbyClient.buildPlaybackStream(item: items[2], baseURL: baseURL, token: auth.accessToken)
        XCTAssertFalse(mp4Stream.isHLS)
        XCTAssertTrue(mp4Stream.url.absoluteString.contains("Static=true"))
    }
    func testWebDAVPropfindXMLParser() throws {
        let baseURL = try XCTUnwrap(URL(string: "http://192.168.1.10:5244/dav/"))
        let xml = Data((
            "<?xml version=\"1.0\" encoding=\"utf-8\"?>"
            + "<D:multistatus xmlns:D=\"DAV:\">"
            + "<D:response><D:href>/dav/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>"
            + "<D:response><D:href>/dav/%E7%94%B5%E5%BD%B1/</D:href><D:propstat><D:prop><D:displayname>电影</D:displayname><D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>"
            + "<D:response><D:href>/dav/Sample_2160p.mp4</D:href><D:propstat><D:prop><D:displayname>Sample_2160p.mp4</D:displayname><D:getcontentlength>52428800</D:getcontentlength><D:resourcetype/></D:prop></D:propstat></D:response>"
            + "<D:response><D:href>/dav/poster.jpg</D:href><D:propstat><D:prop><D:displayname>poster.jpg</D:displayname><D:resourcetype/></D:prop></D:propstat></D:response>"
            + "</D:multistatus>"
        ).utf8)

        let parsed = WebDAVClient.parsePropfindXML(xml, baseURL: baseURL)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertTrue(parsed[0].isDirectory)
        XCTAssertEqual(parsed[0].name, "电影")
        XCTAssertFalse(parsed[1].isDirectory)
        XCTAssertEqual(parsed[1].name, "Sample_2160p.mp4")

        let stream = try WebDAVClient.buildPlaybackStream(item: parsed[1], username: "admin", password: "secret")
        XCTAssertEqual(stream.url.absoluteString, "http://192.168.1.10:5244/dav/Sample_2160p.mp4")
        XCTAssertTrue(stream.headers["Authorization"]?.hasPrefix("Basic ") == true)
    }
    @MainActor
    func testMediaSourceStoreAndCloudPlaybackRequest() throws {
        let suiteName = "glassmpv.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = MediaSourceStore(defaults: defaults, storageKey: "testAccounts", useKeychain: false)
        let quark = MediaSourceAccount(kind: .quark, name: "我的夸克")
        store.addOrUpdate(account: quark, secret: "cookie=xyz")
        XCTAssertEqual(store.accounts.count, 1)
        XCTAssertEqual(store.secret(for: quark.id), "cookie=xyz")

        let storeReloaded = MediaSourceStore(defaults: defaults, storageKey: "testAccounts", useKeychain: false)
        XCTAssertEqual(storeReloaded.accounts.first?.name, "我的夸克")

        let coordinator = PlayerCoordinator()
        defer { coordinator.closeToHome() }
        let u1 = try XCTUnwrap(URL(string: "https://cdn.example.com/a.mp4"))
        let u2 = try XCTUnwrap(URL(string: "https://cdn.example.com/a_4k.m3u8"))
        let alt1 = StreamVariantOption(id: "orig", label: "原画直链", url: u1, headers: [:], isHLS: false)
        let alt2 = StreamVariantOption(id: "4k", label: "夸克 4K", url: u2, headers: [:], isHLS: true)
        let req = PlaybackMediaRequest(
            url: u1,
            headers: ["Referer": "https://pan.quark.cn/"],
            displayTitle: "Test.mp4",
            sourceLabel: "夸克 · 原画直链",
            alternatives: [alt1, alt2]
        )
        coordinator.openCloudStream(req)
        XCTAssertEqual(coordinator.currentURL, u1)
        XCTAssertEqual(coordinator.currentStreamVariants.count, 2)
        XCTAssertTrue(coordinator.opticalFlowController.isRemoteStream)

        coordinator.switchStreamVariant(alt2)
        XCTAssertEqual(coordinator.currentURL, u2)
        XCTAssertEqual(coordinator.activeMediaRequest?.sourceLabel, "夸克 4K")

        store.delete(accountID: quark.id)
        XCTAssertTrue(store.accounts.isEmpty)
    }
    func testQuarkQRLoginParsingAndURLBuilder() throws {
        let qrURL = QuarkDriveClient.buildQRLoginURL(token: "tok_abc_123")
        XCTAssertTrue(qrURL.absoluteString.contains("su.quark.cn/4_eMHBJ"))
        XCTAssertTrue(qrURL.absoluteString.contains("token=tok_abc_123"))
        XCTAssertTrue(qrURL.absoluteString.contains("client_id=532"))

        let tokenJSON = Data("{\"status\":2000000,\"message\":\"ok\",\"data\":{\"members\":{\"token\":\"sta33633316wsy\"}}}".utf8)
        XCTAssertEqual(try QuarkDriveClient.parseQRTokenJSON(tokenJSON), "sta33633316wsy")

        let pendingJSON = Data("{\"status\":50004001,\"message\":\"Query result is empty\"}".utf8)
        XCTAssertEqual(try QuarkDriveClient.parseQRPollJSON(pendingJSON), .pending)

        let expiredJSON = Data("{\"status\":50004002,\"message\":\"qrcode expired\"}".utf8)
        XCTAssertEqual(try QuarkDriveClient.parseQRPollJSON(expiredJSON), .expired)

        let authJSON = Data("{\"status\":2000000,\"message\":\"ok\",\"data\":{\"members\":{\"service_ticket\":\"st_ticket_999\"}}}".utf8)
        XCTAssertEqual(try QuarkDriveClient.parseQRPollJSON(authJSON), .authorized(serviceTicket: "st_ticket_999"))

        let mergedCookie = LocalHTTPStreamProxy.mergeSetCookieHeaders(
            ["__puus=bootstrapped_puus_val; Path=/; HttpOnly"],
            into: "__pus=keep_pus_val; uid=101"
        )
        XCTAssertTrue(mergedCookie.contains("__pus=keep_pus_val"))
        XCTAssertTrue(mergedCookie.contains("__puus=bootstrapped_puus_val"))
    }
    func testSubtitleParserSRTWebVTTASSAndActiveLookup() {
        let srt = """
        1
        00:00:01,500 --> 00:00:04,200
        <i>第一句字幕</i>
        第二行内容

        2
        00:00:05,000 --> 00:00:08,000
        {\\an8}顶部注释
        """
        let srtCues = SubtitleParser.parse(text: srt, fileExtension: "srt")
        XCTAssertEqual(srtCues.count, 2)
        XCTAssertEqual(srtCues[0].text, "第一句字幕\n第二行内容")
        XCTAssertEqual(srtCues[1].text, "顶部注释")

        let activeAt2 = SubtitleParser.activeCues(in: srtCues, at: 2.0, offset: 0)
        XCTAssertEqual(activeAt2.map(\.text), ["第一句字幕\n第二行内容"])
        let activeWithOffset = SubtitleParser.activeCues(in: srtCues, at: 4.5, offset: 1.0)
        XCTAssertEqual(activeWithOffset.map(\.text), ["顶部注释"])

        let vtt = """
        WEBVTT

        NOTE comment ignored

        00:10.000 --> 00:12.500 align:start position:10%
        <c.cyan>WebVTT Cue</c>
        """
        let vttCues = SubtitleParser.parse(text: vtt, fileExtension: "vtt")
        XCTAssertEqual(vttCues.count, 1)
        XCTAssertEqual(vttCues[0].startTime, 10.0, accuracy: 0.001)
        XCTAssertEqual(vttCues[0].text, "WebVTT Cue")

        let ass = """
        [Script Info]
        Title: Test

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
        Dialogue: 0,0:01:02.50,0:01:05.75,Default,,0,0,0,,{\\pos(100,200)}Hello, World\\N第二行
        """
        let assCues = SubtitleParser.parse(text: ass, fileExtension: "ass")
        XCTAssertEqual(assCues.count, 1)
        XCTAssertEqual(assCues[0].startTime, 62.50, accuracy: 0.001)
        XCTAssertEqual(assCues[0].endTime, 65.75, accuracy: 0.001)
        XCTAssertEqual(assCues[0].text, "Hello, World\n第二行")
    }
    @MainActor
    func testWatchHistoryStorePersistenceProgressAndContinueWatching() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("glassmpv_history_test_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let accountID = UUID()
        let cloudItem = CloudMediaItem(
            id: "fid_028",
            name: "028.mp4",
            isDirectory: false,
            sizeBytes: 1_024_000,
            durationSeconds: 3000,
            fileExtension: "mp4",
            subtitle: "MP4 · 4K",
            sourceKind: .quark
        )
        let entryID = WatchHistoryEntry.makeEntryID(
            sourceKind: .quark,
            accountID: accountID,
            cloudItemID: cloudItem.id
        )

        let store1 = WatchHistoryStore(storageDirectory: tempDir)
        let saved = store1.upsertProgress(
            id: entryID,
            title: "028.mp4",
            subtitle: "MP4 · 4K",
            sourceKind: .quark,
            sourceBadge: "夸克",
            accountID: accountID,
            cloudItem: cloudItem,
            positionSeconds: 750,
            durationSeconds: 3000
        )
        XCTAssertEqual(saved.progress, 0.25, accuracy: 0.001)
        XCTAssertFalse(saved.isCompleted)
        XCTAssertEqual(saved.remainingText, "剩余 37 分钟")
        XCTAssertEqual(store1.continueWatchingEntries.count, 1)

        // 重建实例验证磁盘持久化与自动标为已看完逻辑
        let store2 = WatchHistoryStore(storageDirectory: tempDir)
        let reloaded = try XCTUnwrap(store2.entry(forCloudItemID: "fid_028", accountID: accountID))
        XCTAssertEqual(reloaded.positionSeconds, 750, accuracy: 0.01)

        let completed = store2.upsertProgress(
            id: entryID,
            title: "028.mp4",
            sourceKind: .quark,
            accountID: accountID,
            cloudItem: cloudItem,
            positionSeconds: 2900,
            durationSeconds: 3000
        )
        XCTAssertTrue(completed.isCompleted)
        XCTAssertEqual(completed.remainingText, "已看完")
        XCTAssertTrue(store2.continueWatchingEntries.isEmpty)

        store2.remove(id: entryID)
        XCTAssertTrue(store2.entries.isEmpty)
    }
    @MainActor
    func testUserPreferencesStorePinnedFoldersAndSkipIntro() throws {
        let suiteName = "glassmpv.prefs.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let store = UserPreferencesStore(defaults: defaults)
        XCTAssertTrue(store.continuousPlayback)
        XCTAssertTrue(store.gesturesEnabled)
        XCTAssertEqual(store.skipIntervalSeconds, 10)
        XCTAssertEqual(store.defaultSkipIntroSeconds, 85)
        XCTAssertFalse(store.showDeveloperHUD)

        store.continuousPlayback = false
        store.skipIntervalSeconds = 15
        let account = MediaSourceAccount(kind: .quark, name: "主力夸克")
        store.togglePin(account: account, folderKey: "folder_1", folderTitle: "追剧合集")
        XCTAssertTrue(store.isPinned(accountID: account.id, folderKey: "folder_1"))

        let folderKey = PinnedFolder.makeID(accountID: account.id, folderKey: "folder_1")
        XCTAssertEqual(store.introDuration(forFolderKey: folderKey), 85)
        store.setIntroDuration(105, forFolderKey: folderKey)
        XCTAssertEqual(store.introDuration(forFolderKey: folderKey), 105)
        XCTAssertTrue(store.hasCustomIntroDuration(forFolderKey: folderKey))

        let reloaded = UserPreferencesStore(defaults: defaults)
        XCTAssertFalse(reloaded.continuousPlayback)
        XCTAssertEqual(reloaded.skipIntervalSeconds, 15)
        XCTAssertEqual(reloaded.pinnedFolders.count, 1)
        XCTAssertEqual(reloaded.pinnedFolders.first?.folderTitle, "追剧合集")
        XCTAssertEqual(reloaded.introDuration(forFolderKey: folderKey), 105)

        reloaded.clearIntroDuration(forFolderKey: folderKey)
        XCTAssertEqual(reloaded.introDuration(forFolderKey: folderKey), 85)
        reloaded.removePins(forAccountID: account.id)
        XCTAssertTrue(reloaded.pinnedFolders.isEmpty)
    }

    @MainActor
    func testInterpolationEnginePreferencePersistenceAndCoordinatorSwitch() throws {
        let suiteName = "glassmpv.engine.prefs.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = UserPreferencesStore(defaults: defaults)
        XCTAssertEqual(store.interpolationEnginePreference, .aneNeural)
        store.interpolationEnginePreference = .gpu4KNative

        let reloaded = UserPreferencesStore(defaults: defaults)
        XCTAssertEqual(reloaded.interpolationEnginePreference, .gpu4KNative)

        let coordinator = PlayerCoordinator()
        let savedPref = coordinator.preferencesStore.interpolationEnginePreference
        defer {
            coordinator.preferencesStore.interpolationEnginePreference = savedPref
            coordinator.closeToHome()
        }
        coordinator.setInterpolationEnginePreference(.gpu4KNative)
        XCTAssertEqual(coordinator.interpolationEnginePreference, .gpu4KNative)
        XCTAssertEqual(coordinator.opticalFlowController.interpolationEnginePreference, .gpu4KNative)
        XCTAssertTrue(coordinator.uiAuditLogs.last?.contains("setInterpolationEngine") == true)
    }

    @MainActor
    func testCinematicSubtitleStyleMigrationAndBilingualLayout() throws {
        let suiteName = "glassmpv.substyle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let legacyJSON = Data("""
        {"fontSize":23,"bottomPadding":34,"timeOffsetSeconds":0.25,"backgroundOpacity":0.45,"colorPreset":"纯白"}
        """.utf8)
        defaults.set(legacyJSON, forKey: "glassmpv.subtitle.style.v1")

        let manager = SubtitleManager(defaults: defaults)
        XCTAssertEqual(manager.style.backgroundOpacity, 0.0, accuracy: 0.001)
        XCTAssertEqual(manager.style.colorPreset, .softWhite)
        XCTAssertEqual(manager.style.fontSize, 23.0, accuracy: 0.001)
        XCTAssertEqual(manager.style.bottomPadding, 34.0, accuracy: 0.001)
        XCTAssertEqual(manager.style.timeOffsetSeconds, 0.25, accuracy: 0.001)
        XCTAssertEqual(manager.style.appearancePreset, .cinemaSoft)
        XCTAssertTrue(manager.style.bilingualHierarchy)
        XCTAssertNotNil(defaults.data(forKey: "glassmpv.subtitle.style.v2"))

        var updatedStyle = manager.style
        updatedStyle.applyPreset(.theaterWarm)
        XCTAssertEqual(updatedStyle.colorPreset, .yellow)
        XCTAssertEqual(updatedStyle.fontSize, 23.0, accuracy: 0.001)
        XCTAssertEqual(updatedStyle.bottomPadding, 34.0, accuracy: 0.001)

        let bilingual = SubtitleTextLayout.classifyLines(
            ["这就是我想让你看到的画面\nThis is what I wanted you to see"],
            bilingualHierarchy: true
        )
        XCTAssertEqual(bilingual.count, 2)
        XCTAssertEqual(bilingual[0], StyledSubtitleLine(text: "这就是我想让你看到的画面", isSecondary: false))
        XCTAssertEqual(bilingual[1], StyledSubtitleLine(text: "This is what I wanted you to see", isSecondary: true))

        let flat = SubtitleTextLayout.classifyLines(
            ["这就是我想让你看到的画面\nThis is what I wanted you to see"],
            bilingualHierarchy: false
        )
        XCTAssertTrue(flat.allSatisfy { !$0.isSecondary })
    }

    func testSubtitleSmartMatchingChinesePriorityAndSingleMovieFolder() throws {
        let accountID = UUID()
        func makeCloudTrack(_ id: String, _ name: String) -> SubtitleTrackOption {
            let ext = (name as NSString).pathExtension.lowercased()
            return SubtitleTrackOption(
                id: "cloud:\(id)",
                displayName: name,
                detail: ext.uppercased(),
                source: .externalCloud(
                    candidate: CloudSubtitleCandidate(
                        id: id,
                        name: name,
                        fileExtension: ext,
                        sourceKind: .quark,
                        accountID: accountID
                    )
                )
            )
        }

        let ep1Ch = makeCloudTrack("s1", "Show.S01E01.简体.srt")
        let ep8Eng = makeCloudTrack("s2", "Show.S01E08.eng.srt")
        let ep8Bi = makeCloudTrack("s3", "Show.S01E08.chs&eng.ass")
        let matchedEp8 = SubtitleTrackMatcher.bestAutoSelectTrack(
            from: [ep1Ch, ep8Eng, ep8Bi],
            videoTitle: "Show.S01E08.2160p.HDR.mp4",
            isSingleVideoFolder: false
        )
        XCTAssertEqual(matchedEp8?.id, "cloud:s3")

        // 多集目录中没有匹配集数的字幕时，不误选其他集的字幕
        let noMismatch = SubtitleTrackMatcher.bestAutoSelectTrack(
            from: [ep1Ch, ep8Eng],
            videoTitle: "Show.S01E03.2160p.mp4",
            isSingleVideoFolder: false
        )
        XCTAssertNil(noMismatch)

        // 单片文件夹内即使命名不同，也优先匹配中文字幕
        let movieEng = makeCloudTrack("m1", "English.srt")
        let movieBi = makeCloudTrack("m2", "中英双语特效.ass")
        let singleMovieMatch = SubtitleTrackMatcher.bestAutoSelectTrack(
            from: [movieEng, movieBi],
            videoTitle: "Iron.Man.2008.2160p.mp4",
            isSingleVideoFolder: true
        )
        XCTAssertEqual(singleMovieMatch?.id, "cloud:m2")

        // 用户显式偏好优先于默认匹配
        let preferred = SubtitleTrackMatcher.bestAutoSelectTrack(
            from: [movieEng, movieBi],
            videoTitle: "Iron.Man.2008.2160p.mp4",
            preferredTrackID: "cloud:m1",
            isSingleVideoFolder: true
        )
        XCTAssertEqual(preferred?.id, "cloud:m1")
    }

    @MainActor
    func testWatchHistoryCloudFolderAndSubtitlePersistenceAndQuarkParentParsing() throws {
        let dlJSON = Data("{\"code\":0,\"data\":[{\"download_url\":\"https://cdn.example.com/movie.mp4\",\"pdir_fid\":\"dir_parent_88\"}]}".utf8)
        let dlInfo = try QuarkDriveClient.parseDownloadInfoJSON(dlJSON)
        XCTAssertEqual(dlInfo.url.absoluteString, "https://cdn.example.com/movie.mp4")
        XCTAssertEqual(dlInfo.parentFid, "dir_parent_88")

        let pathJSON = Data("""
        {"code":0,"data":[{"fid":"file_99","path":[{"fid":"0","file_name":"根目录"},{"fid":"dir_movie_77","file_name":"漫威合集"},{"fid":"file_99","file_name":"Iron.Man.mp4"}]}]}
        """.utf8)
        XCTAssertEqual(QuarkDriveClient.parseParentFolderIDFromPathJSON(pathJSON, targetFid: "file_99"), "dir_movie_77")

        let davFile = try XCTUnwrap(URL(string: "http://192.168.1.10:5244/dav/Movies/Iron%20Man/movie.mkv"))
        XCTAssertEqual(
            WebDAVClient.parentDirectoryURL(for: davFile)?.absoluteString,
            "http://192.168.1.10:5244/dav/Movies/Iron%20Man/"
        )

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("glassmpv_hist_sub_\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let accountID = UUID()
        let subCand = CloudSubtitleCandidate(
            id: "sub_fid_1",
            name: "Iron.Man.2008.chs&eng.ass",
            fileExtension: "ass",
            sourceKind: .quark,
            accountID: accountID
        )
        let item = CloudMediaItem(
            id: "file_99",
            name: "Iron.Man.2008.mkv",
            isDirectory: false,
            durationSeconds: 7200,
            fileExtension: "mkv",
            sourceKind: .quark,
            parentFolderKey: "dir_movie_77"
        )
        let entryID = WatchHistoryEntry.makeEntryID(sourceKind: .quark, accountID: accountID, cloudItemID: item.id)

        let store1 = WatchHistoryStore(storageDirectory: tempDir)
        _ = store1.upsertProgress(
            id: entryID,
            title: item.name,
            sourceKind: .quark,
            accountID: accountID,
            cloudItem: item,
            cloudParentFolderKey: "dir_movie_77",
            folderKey: PinnedFolder.makeID(accountID: accountID, folderKey: "dir_movie_77"),
            subtitleCandidates: [subCand],
            selectedSubtitleTrackID: "cloud:sub_fid_1",
            positionSeconds: 120,
            durationSeconds: 7200
        )
        // 后续进度 tick 不传字幕字段时，不应抹除已保存的目录与字幕缓存
        _ = store1.upsertProgress(
            id: entryID,
            title: item.name,
            sourceKind: .quark,
            accountID: accountID,
            cloudItem: item,
            positionSeconds: 240,
            durationSeconds: 7200
        )

        let store2 = WatchHistoryStore(storageDirectory: tempDir)
        let reloaded = try XCTUnwrap(store2.entry(forCloudItemID: "file_99", accountID: accountID))
        XCTAssertEqual(reloaded.cloudParentFolderKey, "dir_movie_77")
        XCTAssertEqual(reloaded.cachedSubtitleCandidates?.count, 1)
        XCTAssertEqual(reloaded.selectedSubtitleTrackID, "cloud:sub_fid_1")

        store2.updateSubtitleContext(
            forID: entryID,
            cloudParentFolderKey: "dir_updated_99",
            selectedSubtitleTrackID: .some(nil)
        )
        let store3 = WatchHistoryStore(storageDirectory: tempDir)
        let afterUpdate = try XCTUnwrap(store3.entry(forID: entryID))
        XCTAssertEqual(afterUpdate.cloudParentFolderKey, "dir_updated_99")
        XCTAssertNil(afterUpdate.selectedSubtitleTrackID)
    }
}
