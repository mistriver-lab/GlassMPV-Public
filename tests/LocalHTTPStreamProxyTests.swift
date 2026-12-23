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

final class LocalHTTPStreamProxyTests: XCTestCase {
    func testLocalHTTPStreamProxyParsersCookieMergeAndHLSRewrite() throws {
        let rawHTTP = "GET /stream/tok1/video.mp4?x=1 HTTP/1.1\r\nHost: 127.0.0.1:8080\r\nRange: bytes=0-1023\r\n\r\n"
        let parsed = try XCTUnwrap(LocalHTTPStreamProxy.parseHTTPRequestHead(rawHTTP))
        XCTAssertEqual(parsed.method, "GET")
        XCTAssertEqual(parsed.path, "/stream/tok1/video.mp4")
        XCTAssertEqual(parsed.rangeHeader, "bytes=0-1023")

        let merged = LocalHTTPStreamProxy.mergeSetCookieHeaders(
            ["__puus=new_token_999; Path=/; HttpOnly", "__extra=val2; Secure"],
            into: "__pus=keep1; __puus=old_token_111; uid=42"
        )
        XCTAssertTrue(merged.contains("__pus=keep1"))
        XCTAssertTrue(merged.contains("__puus=new_token_999"))
        XCTAssertFalse(merged.contains("old_token_111"))
        XCTAssertTrue(merged.contains("__extra=val2"))

        let baseURL = try XCTUnwrap(URL(string: "https://cdn.quark.cn/hls/master.m3u8"))
        let manifest = "#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\nseg_000.m4s\nhttps://other.cdn.cn/seg_001.m4s\n"
        let rewritten = LocalHTTPStreamProxy.rewriteHLSManifest(manifest, baseURL: baseURL) { child in
            URL(string: "http://127.0.0.1:9999/sub/" + child.lastPathComponent)!
        }
        XCTAssertTrue(rewritten.contains("URI=\"http://127.0.0.1:9999/sub/init.mp4\""))
        XCTAssertTrue(rewritten.contains("http://127.0.0.1:9999/sub/seg_000.m4s"))
        XCTAssertTrue(rewritten.contains("http://127.0.0.1:9999/sub/seg_001.m4s"))
    }
    func testLocalHTTPStreamProxyLiveLoopbackRoundTrip() async throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let upstreamListener = try NWListener(using: params)
        final class StubCapture: @unchecked Sendable {
            private let lock = NSLock()
            private let readySem = DispatchSemaphore(value: 0)
            private var receivedHeaderText = ""
            private var port: UInt16 = 0
            private var refreshedCookie = ""

            func markReady(port: UInt16) {
                lock.lock()
                self.port = port
                lock.unlock()
                readySem.signal()
            }

            func waitForPort() -> UInt16 {
                _ = readySem.wait(timeout: .now() + 2.0)
                lock.lock()
                let p = port
                lock.unlock()
                return p
            }

            func recordRequest(_ text: String) {
                lock.lock()
                receivedHeaderText = text
                lock.unlock()
            }

            func recordRefreshedCookie(_ cookie: String) {
                lock.lock()
                refreshedCookie = cookie
                lock.unlock()
            }

            func snapshot() -> (headerText: String, cookie: String) {
                lock.lock()
                let res = (receivedHeaderText, refreshedCookie)
                lock.unlock()
                return res
            }
        }
        let capture = StubCapture()
        let stubQueue = DispatchQueue(label: "com.glassmpv.test.upstream")

        upstreamListener.stateUpdateHandler = { state in
            if case .ready = state {
                capture.markReady(port: upstreamListener.port?.rawValue ?? 0)
            }
        }
        upstreamListener.newConnectionHandler = { conn in
            conn.start(queue: stubQueue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                if let data, let text = String(data: data, encoding: .utf8) {
                    capture.recordRequest(text)
                }
                let body = Data("GLASSMPV_OK".utf8)
                let resp = "HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nContent-Length: \(body.count)\r\nSet-Cookie: __puus=fresh_cookie_777; Path=/\r\nConnection: close\r\n\r\n"
                var packet = Data(resp.utf8)
                packet.append(body)
                conn.send(content: packet, completion: .contentProcessed { _ in
                    conn.cancel()
                })
            }
        }
        upstreamListener.start(queue: stubQueue)
        defer {
            upstreamListener.cancel()
            LocalHTTPStreamProxy.shared.resetRoutes()
        }

        let stubPort = capture.waitForPort()
        XCTAssertGreaterThan(stubPort, 0)

        let upstreamURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(stubPort)/movie.mp4"))
        let proxyURL = LocalHTTPStreamProxy.shared.registerStream(
            url: upstreamURL,
            headers: [
                "Cookie": "__puus=stale_cookie_111",
                "Referer": "https://pan.quark.cn/"
            ],
            isHLS: false,
            onCookieUpdate: { updated in
                capture.recordRefreshedCookie(updated)
            }
        )
        XCTAssertEqual(proxyURL.host, "127.0.0.1")

        let (data, response) = try await URLSession.shared.data(from: proxyURL)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(String(data: data, encoding: .utf8), "GLASSMPV_OK")

        let snap = capture.snapshot()
        XCTAssertTrue(snap.headerText.contains("__puus=stale_cookie_111"))
        XCTAssertTrue(snap.headerText.contains("https://pan.quark.cn/"))
        XCTAssertTrue(snap.cookie.contains("__puus=fresh_cookie_777"))
    }
    func testLocalHTTPStreamProxyHEV1ToHVC1RewriteAndChunkBoundary() throws {
        func makeVisualSampleEntry(fourCC: String, width: UInt16, height: UInt16, includeHVCC: Bool) -> Data {
            var entry = Data()
            var sizePlaceholder = UInt32(0).bigEndian
            withUnsafeBytes(of: &sizePlaceholder) { entry.append(contentsOf: $0) }
            entry.append(contentsOf: fourCC.utf8.prefix(4))
            entry.append(contentsOf: [UInt8](repeating: 0, count: 6)) // reserved[6]
            var dataRefIdx = UInt16(1).bigEndian
            withUnsafeBytes(of: &dataRefIdx) { entry.append(contentsOf: $0) }
            entry.append(contentsOf: [UInt8](repeating: 0, count: 16)) // pre_defined + reserved + horiz/vert/etc
            var w = width.bigEndian
            var h = height.bigEndian
            withUnsafeBytes(of: &w) { entry.append(contentsOf: $0) }
            withUnsafeBytes(of: &h) { entry.append(contentsOf: $0) }
            entry.append(contentsOf: [UInt8](repeating: 0, count: 46)) // resolution + frame_count + compressorname[32]
            var depth = UInt16(0x0018).bigEndian
            var preDef = UInt16(0xFFFF).bigEndian
            withUnsafeBytes(of: &depth) { entry.append(contentsOf: $0) }
            withUnsafeBytes(of: &preDef) { entry.append(contentsOf: $0) }
            if includeHVCC {
                var childLen = UInt32(16).bigEndian
                withUnsafeBytes(of: &childLen) { entry.append(contentsOf: $0) }
                entry.append(contentsOf: "hvcC".utf8)
                entry.append(contentsOf: [UInt8](repeating: 0x01, count: 8))
            } else {
                entry.append(contentsOf: [UInt8](repeating: 0x00, count: 16))
            }
            var totalLen = UInt32(entry.count).bigEndian
            entry.replaceSubrange(0..<4, with: withUnsafeBytes(of: &totalLen) { Data($0) })
            return entry
        }

        let validHEV1 = makeVisualSampleEntry(fourCC: "hev1", width: 1920, height: 1080, includeHVCC: true)
        let prefixNoise = Data([0x11, 0x22, 0x33]) + Data("mdat_hev1_payload_bytes".utf8)
        var randomFalseHEV1 = makeVisualSampleEntry(fourCC: "hev1", width: 1920, height: 1080, includeHVCC: false)
        randomFalseHEV1[20] = 0xAA // corrupt non-hvcC noise box

        var packet = Data()
        packet.append(prefixNoise)
        packet.append(validHEV1)
        packet.append(randomFalseHEV1)

        var oneShot = packet
        let count = LocalHTTPStreamProxy.patchHEV1ToHVC1(in: &oneShot)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(oneShot.count, packet.count)
        let entrySlice = Data(oneShot[prefixNoise.count..<(prefixNoise.count + validHEV1.count)])
        XCTAssertEqual(String(data: entrySlice.subdata(in: 4..<8), encoding: .utf8), "hvc1")
        XCTAssertTrue(String(decoding: oneShot.prefix(prefixNoise.count), as: UTF8.self).contains("hev1"))
        let untouchedSlice = Data(oneShot[(prefixNoise.count + validHEV1.count)...])
        XCTAssertEqual(String(data: untouchedSlice.subdata(in: 4..<8), encoding: .utf8), "hev1")

        // 切分跨 "hev1" 与 "hvcC" 边界的流式重组校验
        var patcher = MP4HEV1StreamPatcher()
        let splitPoints = [0, 5, prefixNoise.count + 6, prefixNoise.count + 40, prefixNoise.count + 90, packet.count]
        var streamed = Data()
        for idx in 0..<(splitPoints.count - 1) {
            let chunk = packet.subdata(in: splitPoints[idx]..<splitPoints[idx + 1])
            streamed.append(patcher.processChunk(chunk))
        }
        streamed.append(patcher.flush())
        XCTAssertEqual(streamed, oneShot)
    }
    func testLocalHTTPStreamProxyErrorStatusAndMediaHeaders() async throws {
        let mediaHdrs = QuarkDriveClient.mediaHeaders(cookie: " __puus=fresh_cookie ")
        XCTAssertEqual(mediaHdrs["Cookie"], "__puus=fresh_cookie")
        XCTAssertEqual(mediaHdrs["Accept"], "*/*")
        XCTAssertEqual(mediaHdrs["Referer"], "https://pan.quark.cn/")
        XCTAssertNil(mediaHdrs["Origin"])

        let timedOutErr = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: nil)
        XCTAssertEqual(LocalHTTPStreamProxy.httpErrorStatus(for: timedOutErr), "504 Gateway Timeout")

        let cannotConnectErr = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost, userInfo: nil)
        XCTAssertEqual(LocalHTTPStreamProxy.httpErrorStatus(for: cannotConnectErr), "502 Bad Gateway")

        final class LogBox: @unchecked Sendable {
            private let lock = NSLock()
            private var logs: [String] = []
            func append(_ line: String) {
                lock.lock()
                logs.append(line)
                lock.unlock()
            }
            func snapshot() -> [String] {
                lock.lock()
                let copy = logs
                lock.unlock()
                return copy
            }
        }
        let logBox = LogBox()
        let deadPortURL = try XCTUnwrap(URL(string: "http://127.0.0.1:1/unreachable.mp4"))
        let proxyURL = LocalHTTPStreamProxy.shared.registerStream(
            url: deadPortURL,
            headers: mediaHdrs,
            isHLS: false,
            onLog: { msg in
                logBox.append(msg)
            }
        )
        defer { LocalHTTPStreamProxy.shared.resetRoutes() }

        let (_, response) = try await URLSession.shared.data(from: proxyURL)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 502)
        XCTAssertTrue(logBox.snapshot().contains(where: { $0.contains("[proxy][error]") }))
    }
    func testMP4HEV1StreamPatcherBoxAwareMdatSkipAndTailMoov() {
        func makeBox(fourCC: String, payload: Data) -> Data {
            var box = Data()
            var total = UInt32(8 + payload.count).bigEndian
            withUnsafeBytes(of: &total) { box.append(contentsOf: $0) }
            box.append(contentsOf: fourCC.utf8.prefix(4))
            box.append(payload)
            return box
        }

        func makeValidHEV1Entry(width: UInt16, height: UInt16) -> Data {
            var entry = Data()
            var sizePlaceholder = UInt32(0).bigEndian
            withUnsafeBytes(of: &sizePlaceholder) { entry.append(contentsOf: $0) }
            entry.append(contentsOf: "hev1".utf8)
            entry.append(contentsOf: [UInt8](repeating: 0, count: 6))
            var dataRefIdx = UInt16(1).bigEndian
            withUnsafeBytes(of: &dataRefIdx) { entry.append(contentsOf: $0) }
            entry.append(contentsOf: [UInt8](repeating: 0, count: 16))
            var w = width.bigEndian
            var h = height.bigEndian
            withUnsafeBytes(of: &w) { entry.append(contentsOf: $0) }
            withUnsafeBytes(of: &h) { entry.append(contentsOf: $0) }
            entry.append(contentsOf: [UInt8](repeating: 0, count: 46))
            var depth = UInt16(0x0018).bigEndian
            var preDef = UInt16(0xFFFF).bigEndian
            withUnsafeBytes(of: &depth) { entry.append(contentsOf: $0) }
            withUnsafeBytes(of: &preDef) { entry.append(contentsOf: $0) }
            var childLen = UInt32(16).bigEndian
            withUnsafeBytes(of: &childLen) { entry.append(contentsOf: $0) }
            entry.append(contentsOf: "hvcC".utf8)
            entry.append(contentsOf: [UInt8](repeating: 0x01, count: 8))
            var totalLen = UInt32(entry.count).bigEndian
            entry.replaceSubrange(0..<4, with: withUnsafeBytes(of: &totalLen) { Data($0) })
            return entry
        }

        let ftyp = makeBox(fourCC: "ftyp", payload: Data("isom\0\0\u{02}\0isomiso2mp41".utf8))
        let fakeEntryInsideMdat = makeValidHEV1Entry(width: 3840, height: 2160)
        let mdatPayload = Data(repeating: 0xAA, count: 4096) + fakeEntryInsideMdat + Data(repeating: 0x55, count: 4096)
        let mdat = makeBox(fourCC: "mdat", payload: mdatPayload)
        let tailMoovPayload = Data("trak_stbl_stsd".utf8) + makeValidHEV1Entry(width: 3840, height: 2160)
        let tailMoov = makeBox(fourCC: "moov", payload: tailMoovPayload)

        let fullMP4 = ftyp + mdat + tailMoov
        var boxPatcher = MP4HEV1StreamPatcher(startsAtFileOffsetZero: true)
        var out = Data()
        let chunkSize = 1024
        var cursor = 0
        while cursor < fullMP4.count {
            let next = min(fullMP4.count, cursor + chunkSize)
            out.append(boxPatcher.processChunk(fullMP4.subdata(in: cursor..<next)))
            cursor = next
        }
        out.append(boxPatcher.flush())

        XCTAssertEqual(out.count, fullMP4.count)
        let outMdatSlice = out.subdata(in: ftyp.count..<(ftyp.count + mdat.count))
        XCTAssertEqual(outMdatSlice, mdat)
        let outMoovSlice = out.subdata(in: (ftyp.count + mdat.count)..<out.count)
        XCTAssertNotNil(outMoovSlice.range(of: Data("hvc1".utf8)))
        XCTAssertNil(outMoovSlice.range(of: Data("hev1".utf8)))

        let midRangePayload = Data(repeating: 0x3C, count: 81920)
        var midPatcher = MP4HEV1StreamPatcher(startsAtFileOffsetZero: false)
        var midOut = midPatcher.processChunk(midRangePayload)
        midOut.append(midPatcher.flush())
        XCTAssertEqual(midOut, midRangePayload)
    }
    func testLocalHTTPStreamProxyParallelChunkedRangeAndCacheReuse() async throws {
        XCTAssertEqual(
            LocalHTTPStreamProxy.parseContentRangeTotalLength("bytes 0-1/5864456763"),
            5_864_456_763
        )
        XCTAssertNil(LocalHTTPStreamProxy.parseContentRangeTotalLength("bytes 0-1/*"))
        let parsedClosed = try XCTUnwrap(LocalHTTPStreamProxy.parseByteRangeHeader("bytes=100-999", totalLength: 500))
        XCTAssertEqual(parsedClosed.start, 100)
        XCTAssertEqual(parsedClosed.end, 499)
        let parsedOpen = try XCTUnwrap(LocalHTTPStreamProxy.parseByteRangeHeader("bytes=200-", totalLength: 500))
        XCTAssertEqual(parsedOpen.start, 200)
        XCTAssertEqual(parsedOpen.end, 499)
        let parsedSuffix = try XCTUnwrap(LocalHTTPStreamProxy.parseByteRangeHeader("bytes=-50", totalLength: 500))
        XCTAssertEqual(parsedSuffix.start, 450)
        XCTAssertEqual(parsedSuffix.end, 499)

        func makeBox(fourCC: String, payload: Data) -> Data {
            var box = Data()
            var total = UInt32(8 + payload.count).bigEndian
            withUnsafeBytes(of: &total) { box.append(contentsOf: $0) }
            box.append(contentsOf: fourCC.utf8.prefix(4))
            box.append(payload)
            return box
        }

        func makeValidHEV1Entry(width: UInt16, height: UInt16) -> Data {
            var entry = Data()
            var sizePlaceholder = UInt32(0).bigEndian
            withUnsafeBytes(of: &sizePlaceholder) { entry.append(contentsOf: $0) }
            entry.append(contentsOf: "hev1".utf8)
            entry.append(contentsOf: [UInt8](repeating: 0, count: 6))
            var dataRefIdx = UInt16(1).bigEndian
            withUnsafeBytes(of: &dataRefIdx) { entry.append(contentsOf: $0) }
            entry.append(contentsOf: [UInt8](repeating: 0, count: 16))
            var w = width.bigEndian
            var h = height.bigEndian
            withUnsafeBytes(of: &w) { entry.append(contentsOf: $0) }
            withUnsafeBytes(of: &h) { entry.append(contentsOf: $0) }
            entry.append(contentsOf: [UInt8](repeating: 0, count: 46))
            var depth = UInt16(0x0018).bigEndian
            var preDef = UInt16(0xFFFF).bigEndian
            withUnsafeBytes(of: &depth) { entry.append(contentsOf: $0) }
            withUnsafeBytes(of: &preDef) { entry.append(contentsOf: $0) }
            var childLen = UInt32(16).bigEndian
            withUnsafeBytes(of: &childLen) { entry.append(contentsOf: $0) }
            entry.append(contentsOf: "hvcC".utf8)
            entry.append(contentsOf: [UInt8](repeating: 0x01, count: 8))
            var totalLen = UInt32(entry.count).bigEndian
            entry.replaceSubrange(0..<4, with: withUnsafeBytes(of: &totalLen) { Data($0) })
            return entry
        }

        let ftyp = makeBox(fourCC: "ftyp", payload: Data("isom\0\0\u{02}\0isomiso2mp41".utf8))
        let tailMoov = makeBox(
            fourCC: "moov",
            payload: Data("trak_stbl_stsd".utf8) + makeValidHEV1Entry(width: 3840, height: 2160)
        )
        let targetTotalSize = 6 * 1024 * 1024
        let mdatPayloadSize = targetTotalSize - ftyp.count - 8 - tailMoov.count
        let mdat = makeBox(fourCC: "mdat", payload: Data(repeating: 0x5A, count: mdatPayloadSize))
        let fullFileData = ftyp + mdat + tailMoov
        XCTAssertEqual(fullFileData.count, targetTotalSize)

        final class RangeMockServer: @unchecked Sendable {
            private let lock = NSLock()
            private let readySem = DispatchSemaphore(value: 0)
            private var port: UInt16 = 0
            private(set) var recordedRanges: [(start: Int64, end: Int64)] = []
            let bodyData: Data

            init(bodyData: Data) {
                self.bodyData = bodyData
            }

            func markReady(port: UInt16) {
                lock.lock()
                self.port = port
                lock.unlock()
                readySem.signal()
            }

            func waitForPort() -> UInt16 {
                _ = readySem.wait(timeout: .now() + 2.0)
                lock.lock()
                let p = port
                lock.unlock()
                return p
            }

            func record(start: Int64, end: Int64) {
                lock.lock()
                recordedRanges.append((start: start, end: end))
                lock.unlock()
            }

            func snapshotRanges() -> [(start: Int64, end: Int64)] {
                lock.lock()
                let copy = recordedRanges
                lock.unlock()
                return copy
            }
        }

        let mockServer = RangeMockServer(bodyData: fullFileData)
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        let stubQueue = DispatchQueue(label: "com.glassmpv.test.parallel.upstream")

        listener.stateUpdateHandler = { state in
            if case .ready = state {
                mockServer.markReady(port: listener.port?.rawValue ?? 0)
            }
        }
        listener.newConnectionHandler = { conn in
            conn.start(queue: stubQueue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let reqText = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let parsed = LocalHTTPStreamProxy.parseHTTPRequestHead(reqText)
                let totalLen = Int64(mockServer.bodyData.count)
                let rangeTuple = parsed?.rangeHeader.flatMap {
                    LocalHTTPStreamProxy.parseByteRangeHeader($0, totalLength: totalLen)
                } ?? (start: 0, end: totalLen - 1)
                mockServer.record(start: rangeTuple.start, end: rangeTuple.end)
                let slice = mockServer.bodyData.subdata(in: Int(rangeTuple.start)..<Int(rangeTuple.end + 1))
                let head = "HTTP/1.1 206 Partial Content\r\nContent-Type: video/mp4\r\nContent-Length: \(slice.count)\r\nContent-Range: bytes \(rangeTuple.start)-\(rangeTuple.end)/\(totalLen)\r\nAccept-Ranges: bytes\r\nConnection: close\r\n\r\n"
                var packet = Data(head.utf8)
                packet.append(slice)
                conn.send(content: packet, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
            }
        }
        listener.start(queue: stubQueue)
        defer {
            listener.cancel()
            LocalHTTPStreamProxy.shared.resetRoutes()
        }

        let port = mockServer.waitForPort()
        XCTAssertGreaterThan(port, 0)

        let upstreamURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/4k_movie.mp4"))
        let proxyURL = LocalHTTPStreamProxy.shared.registerStream(
            url: upstreamURL,
            headers: ["Referer": "https://pan.quark.cn/"],
            isHLS: false
        )

        var probeReq = URLRequest(url: proxyURL)
        probeReq.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        let (probeData, probeResp) = try await URLSession.shared.data(for: probeReq)
        let probeHTTP = try XCTUnwrap(probeResp as? HTTPURLResponse)
        XCTAssertEqual(probeHTTP.statusCode, 206)
        XCTAssertEqual(probeData, fullFileData.subdata(in: 0..<2))

        var fullReq = URLRequest(url: proxyURL)
        fullReq.setValue("bytes=0-\(targetTotalSize - 1)", forHTTPHeaderField: "Range")
        let (streamedData, fullResp) = try await URLSession.shared.data(for: fullReq)
        let fullHTTP = try XCTUnwrap(fullResp as? HTTPURLResponse)
        XCTAssertEqual(fullHTTP.statusCode, 206)
        XCTAssertEqual(streamedData.count, targetTotalSize)
        XCTAssertEqual(streamedData.subdata(in: ftyp.count..<(ftyp.count + mdat.count)), mdat)
        let outMoovSlice = streamedData.subdata(in: (ftyp.count + mdat.count)..<streamedData.count)
        XCTAssertNotNil(outMoovSlice.range(of: Data("hvc1".utf8)))
        XCTAssertNil(outMoovSlice.range(of: Data("hev1".utf8)))

        let upstreamCountAfterFull = mockServer.snapshotRanges().count
        var midReq = URLRequest(url: proxyURL)
        midReq.setValue("bytes=2500000-5000000", forHTTPHeaderField: "Range")
        let (midData, midResp) = try await URLSession.shared.data(for: midReq)
        let midHTTP = try XCTUnwrap(midResp as? HTTPURLResponse)
        XCTAssertEqual(midHTTP.statusCode, 206)
        XCTAssertEqual(midData.count, 5_000_000 - 2_500_000 + 1)
        XCTAssertEqual(midData, fullFileData.subdata(in: 2_500_000..<5_000_001))
        XCTAssertEqual(mockServer.snapshotRanges().count, upstreamCountAfterFull, "已缓存 2MB 分块再次读取应零上游请求命中缓存")
        let chunkSizes = mockServer.snapshotRanges().map { $0.end - $0.start + 1 }
        XCTAssertTrue(chunkSizes.allSatisfy { $0 <= Int64(2 * 1024 * 1024) }, "所有上游分块请求不得超过 2MB")
    }
    func testLocalHTTPStreamProxyHLSAndMislabeledFMP4VariantSwitch() async throws {
        let playJSON = Data((
            "{\"code\":0,\"data\":{\"video_list\":["
            + "{\"resolution\":\"super\",\"format\":\"fmp4\",\"video_info\":{\"url\":\"https://cdn.example.com/1080p_fmp4\",\"format\":\"mp4\"}},"
            + "{\"resolution\":\"high\",\"video_info\":{\"url\":\"https://cdn.example.com/1080p.m3u8\"}}"
            + "]}}"
        ).utf8)
        let headers = QuarkDriveClient.requestHeaders(cookie: "__pus=abc")
        let variants = QuarkDriveClient.parsePlayVariantsJSON(playJSON, headers: headers)
        XCTAssertEqual(variants.count, 2)
        XCTAssertFalse(variants[0].isHLS)
        XCTAssertTrue(variants[1].isHLS)

        let fakeFMP4Payload = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6F, 0x6D]) + Data(repeating: 0x3C, count: 65536)
        let tsPayload = Data(repeating: 0x47, count: 4096)

        final class MockVariantServer: @unchecked Sendable {
            private let lock = NSLock()
            private let readySem = DispatchSemaphore(value: 0)
            private var port: UInt16 = 0

            func markReady(port: UInt16) {
                lock.lock()
                self.port = port
                lock.unlock()
                readySem.signal()
            }

            func waitForPort() -> UInt16 {
                _ = readySem.wait(timeout: .now() + 2.0)
                lock.lock()
                let p = port
                lock.unlock()
                return p
            }
        }
        let server = MockVariantServer()
        let stubQueue = DispatchQueue(label: "com.glassmpv.test.hls_fmp4")
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        listener.stateUpdateHandler = { state in
            if case .ready = state {
                server.markReady(port: listener.port?.rawValue ?? 0)
            }
        }
        listener.newConnectionHandler = { conn in
            conn.start(queue: stubQueue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                let reqStr = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let parsed = LocalHTTPStreamProxy.parseHTTPRequestHead(reqStr)
                let path = parsed?.path ?? ""
                if path.hasPrefix("/playlist.m3u8") {
                    let body = Data("#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6.0,\nseg0.ts\n#EXT-X-ENDLIST\n".utf8)
                    let head = "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.apple.mpegurl\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    var pkt = Data(head.utf8)
                    pkt.append(body)
                    conn.send(content: pkt, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
                } else if path.hasPrefix("/seg0.ts") {
                    let head = "HTTP/1.1 200 OK\r\nContent-Type: video/mp2t\r\nContent-Length: \(tsPayload.count)\r\nConnection: close\r\n\r\n"
                    var pkt = Data(head.utf8)
                    pkt.append(tsPayload)
                    conn.send(content: pkt, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
                } else {
                    let head = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(fakeFMP4Payload.count)\r\nConnection: close\r\n\r\n"
                    var pkt = Data(head.utf8)
                    pkt.append(fakeFMP4Payload)
                    conn.send(content: pkt, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
                }
            }
        }
        listener.start(queue: stubQueue)
        defer {
            listener.cancel()
            LocalHTTPStreamProxy.shared.resetRoutes()
        }

        let port = server.waitForPort()
        XCTAssertGreaterThan(port, 0)

        // 1) 验证真实 HLS manifest 改写 + 子分片透传
        let hlsUpstream = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/playlist.m3u8"))
        let hlsProxy = LocalHTTPStreamProxy.shared.registerStream(
            url: hlsUpstream,
            headers: ["Referer": "https://pan.quark.cn/"],
            isHLS: true
        )
        let (hlsData, hlsResp) = try await URLSession.shared.data(from: hlsProxy)
        XCTAssertEqual((hlsResp as? HTTPURLResponse)?.statusCode, 200)
        let rewrittenText = try XCTUnwrap(String(data: hlsData, encoding: .utf8))
        XCTAssertTrue(rewrittenText.contains("/sub/"))
        let segLine = try XCTUnwrap(
            rewrittenText.components(separatedBy: .newlines).first(where: { $0.hasPrefix("http://127.0.0.1:") })
        )
        let segURL = try XCTUnwrap(URL(string: segLine))
        let (segData, segResp) = try await URLSession.shared.data(from: segURL)
        XCTAssertEqual((segResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(segData, tsPayload)

        // 2) 验证即使误传 isHLS=true 的二进制 fmp4 流也能毫秒级直传而不卡死
        let fmp4Upstream = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/1080p_fmp4?auth=1"))
        let fmp4Proxy = LocalHTTPStreamProxy.shared.registerStream(
            url: fmp4Upstream,
            headers: ["Referer": "https://pan.quark.cn/"],
            isHLS: true
        )
        let (binData, binResp) = try await URLSession.shared.data(from: fmp4Proxy)
        XCTAssertEqual((binResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(binData, fakeFMP4Payload)
    }
    func testMemoryGuardsDrawableCapAndHLSSegment400RetryURL() {
        // 1. 1440×810 无画质增强不膨胀 2560px 画布，4K 保持 2560px
        XCTAssertEqual(
            SampleBufferDisplayContainerView.recommendedFlowWarpMetalMaxLongSide(
                sourceWidth: 1440,
                sourceHeight: 810,
                outputFPS: 120.0,
                hasQualityEnhancement: false
            ),
            1440.0
        )
        XCTAssertEqual(
            SampleBufferDisplayContainerView.recommendedFlowWarpMetalMaxLongSide(
                sourceWidth: 3840,
                sourceHeight: 2160,
                outputFPS: 120.0,
                hasQualityEnhancement: false
            ),
            2560.0
        )
        XCTAssertEqual(
            SampleBufferDisplayContainerView.recommendedFlowWarpMetalMaxLongSide(
                sourceWidth: 1440,
                sourceHeight: 810,
                outputFPS: 120.0,
                hasQualityEnhancement: true
            ),
            2560.0
        )

        // 2. 分块 LRU 内存窗口按设备物理内存分级扩容（36..80 chunks，适配 4K 原盘暂停蓄水与多路并发）
        XCTAssertGreaterThanOrEqual(LocalHTTPStreamProxy.maxCachedChunksPolicy, 36)
        XCTAssertLessThanOrEqual(LocalHTTPStreamProxy.maxCachedChunksPolicy, 80)
        let lowMemPolicy = ProxyRouteChunkCache.recommendedBufferPolicy(physicalMemoryBytes: 4 * 1024 * 1024 * 1024)
        XCTAssertEqual(lowMemPolicy.maxCachedChunks, 36)
        XCTAssertEqual(lowMemPolicy.prefetchAheadCount, 24)
        let highMemPolicy = ProxyRouteChunkCache.recommendedBufferPolicy(physicalMemoryBytes: 8 * 1024 * 1024 * 1024)
        XCTAssertEqual(highMemPolicy.maxCachedChunks, 80)
        XCTAssertEqual(highMemPolicy.prefetchAheadCount, 60)

        // 3. HLS .ts 分片 HTTP 400 重试 URL 补全父清单鉴权参数
        let tsNoQuery = URL(string: "https://video-play-h-zb.drive.quark.cn/abc/media-0.ts")!
        let retried = LocalHTTPStreamProxy.buildHLSSegmentRetryURL(
            originalURL: tsNoQuery,
            fallbackQuery: "auth_key=1764000-0-0-deadbeef&di=test"
        )
        XCTAssertEqual(retried?.absoluteString, "https://video-play-h-zb.drive.quark.cn/abc/media-0.ts?auth_key=1764000-0-0-deadbeef&di=test")

        let tsWithQuery = URL(string: "https://video-play-h-zb.drive.quark.cn/abc/media-0.ts?sign=xyz")!
        XCTAssertNil(
            LocalHTTPStreamProxy.buildHLSSegmentRetryURL(
                originalURL: tsWithQuery,
                fallbackQuery: "auth_key=1764000"
            )
        )
    }
    func testProgressiveChunkStreamingTTFBAndPostSeekKeyframeGrace() async throws {
        // 1. 验证真流式分块在慢速 1MB 上游响应完成前先吐出首包（且 bytes=0-1 不触发盲目预取）
        let chunkSize = 1 * 1024 * 1024
        let totalSize = 3 * chunkSize
        final class SlowTrickleMockServer: @unchecked Sendable {
            private let lock = NSLock()
            private let readySem = DispatchSemaphore(value: 0)
            private var port: UInt16 = 0
            private(set) var recordedRanges: [String] = []
            let queue = DispatchQueue(label: "test.slow.trickle.server")

            func markReady(port: UInt16) {
                lock.lock()
                self.port = port
                lock.unlock()
                readySem.signal()
            }

            func waitForPort() -> UInt16 {
                _ = readySem.wait(timeout: .now() + 2.0)
                lock.lock()
                let p = port
                lock.unlock()
                return p
            }

            func recordRange(_ r: String) {
                lock.lock()
                recordedRanges.append(r)
                lock.unlock()
            }

            func snapshotRanges() -> [String] {
                lock.lock()
                let out = recordedRanges
                lock.unlock()
                return out
            }
        }

        let mock = SlowTrickleMockServer()
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        listener.stateUpdateHandler = { state in
            if case .ready = state, let p = listener.port?.rawValue {
                mock.markReady(port: p)
            }
        }
        listener.newConnectionHandler = { conn in
            conn.start(queue: mock.queue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, err in
                guard err == nil, let data, let reqText = String(data: data, encoding: .utf8),
                      let parsed = LocalHTTPStreamProxy.parseHTTPRequestHead(reqText) else {
                    conn.cancel()
                    return
                }
                let rangeStr = parsed.rangeHeader ?? "full"
                mock.recordRange(rangeStr)
                guard let br = LocalHTTPStreamProxy.parseByteRangeHeader(rangeStr, totalLength: Int64(totalSize)) else {
                    conn.cancel()
                    return
                }
                let len = Int(br.end - br.start + 1)
                let head = Data(
                    ("HTTP/1.1 206 Partial Content\r\n"
                        + "Content-Type: video/mp4\r\n"
                        + "Content-Length: \(len)\r\n"
                        + "Content-Range: bytes \(br.start)-\(br.end)/\(totalSize)\r\n"
                        + "Accept-Ranges: bytes\r\n"
                        + "Connection: close\r\n\r\n").utf8
                )
                if br.start == 0 && len > 65_536 {
                    let firstPart = Data(repeating: 0x33, count: 32_768)
                    var firstPacket = head
                    firstPacket.append(firstPart)
                    conn.send(content: firstPacket, completion: .contentProcessed { _ in
                        mock.queue.asyncAfter(deadline: .now() + 1.2) {
                            let rest = Data(repeating: 0x33, count: max(0, len - 32_768))
                            conn.send(content: rest, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                                conn.cancel()
                            })
                        }
                    })
                } else {
                    var fullPacket = head
                    fullPacket.append(Data(repeating: 0x44, count: len))
                    conn.send(content: fullPacket, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                        conn.cancel()
                    })
                }
            }
        }
        listener.start(queue: mock.queue)
        defer {
            listener.cancel()
            LocalHTTPStreamProxy.shared.resetRoutes()
        }

        let port = mock.waitForPort()
        XCTAssertGreaterThan(port, 0)
        let proxyURL = LocalHTTPStreamProxy.shared.registerStream(
            url: URL(string: "http://127.0.0.1:\(port)/slow_4k.mp4")!,
            headers: ["Referer": "https://pan.quark.cn/"],
            isHLS: false
        )

        var probeReq = URLRequest(url: proxyURL)
        probeReq.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        let (probeData, probeResp) = try await URLSession.shared.data(for: probeReq)
        XCTAssertEqual((probeResp as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(probeData.count, 2)

        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(mock.snapshotRanges(), ["bytes=0-1"], "bytes=0-1 元数据探测阶段严禁盲目预取多路大块")

        let streamStart = CFAbsoluteTimeGetCurrent()
        var rangeReq = URLRequest(url: proxyURL)
        rangeReq.setValue("bytes=0-\(2 * chunkSize - 1)", forHTTPHeaderField: "Range")
        let (byteStream, streamResp) = try await URLSession.shared.bytes(for: rangeReq)
        XCTAssertEqual((streamResp as? HTTPURLResponse)?.statusCode, 206)
        var collectedFirstBytes = Data()
        for try await b in byteStream {
            collectedFirstBytes.append(b)
            if collectedFirstBytes.count >= 16_384 {
                break
            }
        }
        let elapsedTTFB = CFAbsoluteTimeGetCurrent() - streamStart
        XCTAssertEqual(collectedFirstBytes.count, 16_384)
        XCTAssertLessThan(elapsedTTFB, 0.80, "1MB 首块仍在缓慢传输(1.2s)时，代理必须先流式吐出首批 16KB 避免卡死")

        // 2. 验证 Seek 落地 1.5s 关键帧宽限窗不重复清空，且真回拖仍正常重置
        var clockGuard = RemoteClockContinuityGuard()
        _ = clockGuard.evaluateTick(mediaClock: 5000.0, pulledSamplePTS: 5000.0, isActivelyPlaying: true)
        clockGuard.beginSeek(targetPTS: 5094.0)
        let landed = clockGuard.evaluateTick(mediaClock: 5094.03, pulledSamplePTS: 5094.80, isActivelyPlaying: true)
        XCTAssertEqual(landed, .resetPipelineAndContinue(activeClockPTS: 5094.03, shouldSubmitSample: true))

        let postSeekKeyframe = clockGuard.evaluateTick(mediaClock: 5094.03, pulledSamplePTS: 5094.03, isActivelyPlaying: true)
        XCTAssertEqual(postSeekKeyframe, .normal(activeClockPTS: 5094.03, shouldSubmitSample: true), "Seek 后音频落地对齐关键帧时不得二次清空光流管线")

        let genuineBackSeek = clockGuard.evaluateTick(mediaClock: 3200.0, pulledSamplePTS: 3200.0, isActivelyPlaying: true)
        XCTAssertEqual(genuineBackSeek, .resetPipelineAndContinue(activeClockPTS: 3200.0, shouldSubmitSample: true))
    }

    func testStreamContainerMagicProbeDetectsMKVHTMLAndMP4() async throws {
        // 1. 纯魔数探测逻辑全格式覆盖
        var mp4Prefix = Data([0x00, 0x00, 0x00, 0x20])
        mp4Prefix.append(Data("ftypisom".utf8))
        let mp4Detected = StreamContainerMagicProbe.detect(prefix: mp4Prefix)
        XCTAssertEqual(mp4Detected, .mp4OrMov)
        XCTAssertTrue(StreamContainerMagicProbe.isNativelyPlayableByAVPlayer(mp4Detected))

        let mkvPrefix = Data([0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x86, 0x81])
        let mkvDetected = StreamContainerMagicProbe.detect(prefix: mkvPrefix)
        XCTAssertEqual(mkvDetected, .mkvOrWebM)
        XCTAssertFalse(StreamContainerMagicProbe.isNativelyPlayableByAVPlayer(mkvDetected))

        let htmlPrefix = Data("<!DOCTYPE html><html>error</html>".utf8)
        XCTAssertEqual(StreamContainerMagicProbe.detect(prefix: htmlPrefix), .htmlOrJSON)
        XCTAssertFalse(StreamContainerMagicProbe.isNativelyPlayableByAVPlayer(.htmlOrJSON))

        let jsonPrefix = Data("{\"code\":403,\"message\":\"expired\"}".utf8)
        XCTAssertEqual(StreamContainerMagicProbe.detect(prefix: jsonPrefix), .htmlOrJSON)

        let hlsPrefix = Data("#EXTM3U\n#EXT-X-VERSION:3".utf8)
        XCTAssertEqual(StreamContainerMagicProbe.detect(prefix: hlsPrefix), .hlsManifest)
        XCTAssertTrue(StreamContainerMagicProbe.isNativelyPlayableByAVPlayer(.hlsManifest))

        // 2. 真实本地 HTTP 回环代理实测：遇到 MKV 流必须在极短时间内触发 onUnsupportedContainer 回调并中止拉流
        let queue = DispatchQueue(label: "test.mkv.probe.upstream")
        final class MKVServerState: @unchecked Sendable {
            private let lock = NSLock()
            private let sem = DispatchSemaphore(value: 0)
            private var port: UInt16 = 0
            private var unsupportedReason: String?

            func setReadyPort(_ p: UInt16) {
                lock.lock()
                port = p
                lock.unlock()
                sem.signal()
            }

            func waitForPort() -> UInt16 {
                _ = sem.wait(timeout: .now() + 2.0)
                lock.lock()
                let out = port
                lock.unlock()
                return out
            }

            func recordUnsupported(_ reason: String) {
                lock.lock()
                unsupportedReason = reason
                lock.unlock()
            }

            func readUnsupportedReason() -> String? {
                lock.lock()
                let out = unsupportedReason
                lock.unlock()
                return out
            }
        }
        let state = MKVServerState()
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: params)
        listener.stateUpdateHandler = { st in
            if case .ready = st, let p = listener.port?.rawValue {
                state.setReadyPort(p)
            }
        }
        listener.newConnectionHandler = { conn in
            conn.start(queue: queue)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { _, _, _, _ in
                var body = Data([0x1A, 0x45, 0xDF, 0xA3, 0xA3, 0x42, 0x86, 0x81, 0x01, 0x42, 0xF7, 0x81])
                body.append(Data(repeating: 0x55, count: 4096))
                let head = Data((
                    "HTTP/1.1 206 Partial Content\r\n"
                    + "Content-Type: application/octet-stream\r\n"
                    + "Content-Length: \(body.count)\r\n"
                    + "Content-Range: bytes 0-\(body.count - 1)/1000000\r\n"
                    + "Accept-Ranges: bytes\r\n"
                    + "Connection: close\r\n\r\n"
                ).utf8)
                var packet = head
                packet.append(body)
                conn.send(content: packet, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                    conn.cancel()
                })
            }
        }
        listener.start(queue: queue)
        defer {
            listener.cancel()
            LocalHTTPStreamProxy.shared.resetRoutes()
        }
        let serverPort = state.waitForPort()
        XCTAssertGreaterThan(serverPort, 0)

        let proxyURL = LocalHTTPStreamProxy.shared.registerStream(
            url: URL(string: "http://127.0.0.1:\(serverPort)/fake.mp4")!,
            headers: ["Referer": "https://pan.quark.cn/"],
            isHLS: false,
            onUnsupportedContainer: { reason in
                state.recordUnsupported(reason)
            }
        )

        var req = URLRequest(url: proxyURL)
        req.setValue("bytes=0-4095", forHTTPHeaderField: "Range")
        _ = try? await URLSession.shared.data(for: req)

        let deadline = Date().addingTimeInterval(2.0)
        var detectedReason = state.readUnsupportedReason()
        while detectedReason == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
            detectedReason = state.readUnsupportedReason()
        }
        XCTAssertNotNil(detectedReason, "MKV 魔数流必须在 2 秒内秒级触发 onUnsupportedContainer")
        XCTAssertTrue(detectedReason?.contains("MKV") == true)
    }

    func testProxyRollingDownloadSpeedAndFormatter() {
        XCTAssertEqual(NetworkSpeedFormatter.format(bytesPerSecond: 0), "0 KB/s")
        XCTAssertEqual(NetworkSpeedFormatter.format(bytesPerSecond: .nan), "0 KB/s")
        XCTAssertEqual(NetworkSpeedFormatter.format(bytesPerSecond: 512), "512 B/s")
        XCTAssertEqual(NetworkSpeedFormatter.format(bytesPerSecond: 850 * 1024), "850 KB/s")
        XCTAssertEqual(NetworkSpeedFormatter.format(bytesPerSecond: 12.4 * 1024 * 1024), "12.4 MB/s")
        XCTAssertNil(NetworkSpeedFormatter.compactBadgeText(bytesPerSecond: 900))
        XCTAssertEqual(NetworkSpeedFormatter.compactBadgeText(bytesPerSecond: 3.5 * 1024 * 1024), "↓ 3.5 MB/s")

        let proxy = LocalHTTPStreamProxy.shared
        proxy.resetDownloadSpeedWindow()
        let t0: CFAbsoluteTime = 1000.0
        proxy.recordNetworkDownloadBytes(2 * 1024 * 1024, at: t0)
        proxy.recordNetworkDownloadBytes(2 * 1024 * 1024, at: t0 + 0.5)
        let activeRate = proxy.currentDownloadBytesPerSecond(now: t0 + 0.9)
        XCTAssertGreaterThan(activeRate, 3.0 * 1024 * 1024)
        XCTAssertEqual(proxy.currentDownloadBytesPerSecond(now: t0 + 5.0), 0, accuracy: 0.01)
        proxy.resetDownloadSpeedWindow()
    }

    func testLocalHTTPStreamProxyLoopbackProbeAndRestartRecovery() throws {
        let proxy = LocalHTTPStreamProxy.shared
        let firstPort = try proxy.ensureStarted()
        XCTAssertGreaterThan(firstPort, 0)
        XCTAssertTrue(
            LocalHTTPStreamProxy.isLoopbackPortAccepting(firstPort),
            "存活的本地代理端口必须通过 Darwin 回环探活"
        )

        proxy.restartListener()
        XCTAssertFalse(
            LocalHTTPStreamProxy.isLoopbackPortAccepting(0),
            "无效端口 0 探活必须返回 false"
        )
        let recoveredPort = try proxy.ensureStarted()
        XCTAssertGreaterThan(recoveredPort, 0)
        XCTAssertTrue(
            LocalHTTPStreamProxy.isLoopbackPortAccepting(recoveredPort),
            "restartListener 后再次 ensureStarted 必须重建可用监听端口"
        )
    }

    func testMP4HEV1StreamPatcherNonMP4MKVImmediatePassthrough() {
        var patcher = MP4HEV1StreamPatcher(startsAtFileOffsetZero: true)
        let mkvHeader = Data([0x1A, 0x45, 0xDF, 0xA3, 0x9F, 0x42, 0x86, 0x81, 0x01, 0x42, 0xF7, 0x81, 0x01])
        let firstChunk = mkvHeader + Data(repeating: 0xAB, count: 1024)
        let out1 = patcher.processChunk(firstChunk)
        XCTAssertEqual(out1, firstChunk, "MKV EBML 首块必须立即原样透传，绝不可滞留缓冲")

        let secondChunk = Data(repeating: 0xCD, count: 2048)
        let out2 = patcher.processChunk(secondChunk)
        XCTAssertEqual(out2, secondChunk)
        XCTAssertTrue(patcher.flush().isEmpty)
        XCTAssertEqual(ProxyRouteChunkCache.chunkSize, 2 * 1024 * 1024)
        XCTAssertEqual(ProxyRouteChunkCache.maxConcurrentPrefetchTasks, 8)
        XCTAssertEqual(ProxyRouteChunkCache.realtimeMaxConcurrentPrefetchTasks, 6)
    }
}
