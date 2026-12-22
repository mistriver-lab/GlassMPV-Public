import Compression
import Foundation
import XCTest
@testable import GlassMusic

// MARK: - GlassMusic Native Extension Runtime & Dual-Track Separation Tests

final class GlassExtensionRuntimeTests: XCTestCase {

    // MARK: - Helper: Minimal Valid ZIP Builder (Stored & Raw Deflate)

    private func makeZip(entries: [(name: String, data: Data, compress: Bool)]) -> Data {
        var archive = Data()
        var centralDirectory = Data()
        var count: UInt16 = 0

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let localOffset = UInt32(archive.count)
            let payload: Data
            let method: UInt16
            if entry.compress && !entry.data.isEmpty {
                let dstCap = max(entry.data.count + 128, 512)
                var dst = [UInt8](repeating: 0, count: dstCap)
                let encoded = entry.data.withUnsafeBytes { srcRaw -> Int in
                    guard let srcPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return dst.withUnsafeMutableBufferPointer { dstPtr -> Int in
                        guard let dstBase = dstPtr.baseAddress else { return 0 }
                        return compression_encode_buffer(dstBase, dstCap, srcPtr, entry.data.count, nil, COMPRESSION_ZLIB)
                    }
                }
                payload = Data(dst.prefix(encoded))
                method = 8
            } else {
                payload = entry.data
                method = 0
            }

            // Local file header
            archive.appendUInt32(0x04034b50)
            archive.appendUInt16(20) // version needed
            archive.appendUInt16(0)  // flags
            archive.appendUInt16(method)
            archive.appendUInt16(0)  // mod time
            archive.appendUInt16(0)  // mod date
            archive.appendUInt32(0)  // crc32 (unused by reader)
            archive.appendUInt32(UInt32(payload.count))
            archive.appendUInt32(UInt32(entry.data.count))
            archive.appendUInt16(UInt16(nameData.count))
            archive.appendUInt16(0)  // extra len
            archive.append(nameData)
            archive.append(payload)

            // Central directory header
            centralDirectory.appendUInt32(0x02014b50)
            centralDirectory.appendUInt16(20)
            centralDirectory.appendUInt16(20)
            centralDirectory.appendUInt16(0)
            centralDirectory.appendUInt16(method)
            centralDirectory.appendUInt16(0)
            centralDirectory.appendUInt16(0)
            centralDirectory.appendUInt32(0)
            centralDirectory.appendUInt32(UInt32(payload.count))
            centralDirectory.appendUInt32(UInt32(entry.data.count))
            centralDirectory.appendUInt16(UInt16(nameData.count))
            centralDirectory.appendUInt16(0)
            centralDirectory.appendUInt16(0)
            centralDirectory.appendUInt16(0)
            centralDirectory.appendUInt16(0)
            centralDirectory.appendUInt32(0)
            centralDirectory.appendUInt32(localOffset)
            centralDirectory.append(nameData)

            count += 1
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDirectory.count)
        archive.append(centralDirectory)

        // End of central directory
        archive.appendUInt32(0x06054b50)
        archive.appendUInt16(0)
        archive.appendUInt16(0)
        archive.appendUInt16(count)
        archive.appendUInt16(count)
        archive.appendUInt32(cdSize)
        archive.appendUInt32(cdOffset)
        archive.appendUInt16(0)
        return archive
    }

    // MARK: - Tests

    func testZipArchiveExtractsStoredAndDeflatedEntries() throws {
        let manifest = Data("{\"id\":\"demo\",\"name\":\"Demo\",\"version\":\"1.0.0\"}".utf8)
        let script = Data(String(repeating: "var x = 42;\n", count: 64).utf8)
        let zip = makeZip(entries: [
            ("plugin.json", manifest, false),
            ("index.js", script, true),
        ])

        let extracted = try GlassZipArchive.extractEntries(from: zip)
        XCTAssertEqual(extracted["plugin.json"], manifest)
        XCTAssertEqual(extracted["index.js"], script)
        XCTAssertEqual(GlassZipArchive.sha256Hex(of: zip).count, 64)
    }

    func testZipArchiveRejectsPathTraversal() {
        let zip = makeZip(entries: [("../evil.js", Data("alert(1)".utf8), false)])
        XCTAssertThrowsError(try GlassZipArchive.extractEntries(from: zip))
    }

    func testManifestDualTrackClassification() throws {
        let audioOnlyJSON = """
        {
          "id": "glassmusic-aggregator",
          "name": { "zh-Hans": "GlassMusic 聚合音源", "en": "Aggregator" },
          "version": "1.0.0",
          "sources": [{ "id": "agg", "requires": ["playback.audio@1"] }]
        }
        """
        let audioManifest = try JSONDecoder().decode(GlassExtensionManifest.self, from: Data(audioOnlyJSON.utf8))
        XCTAssertEqual(audioManifest.displayName, "GlassMusic 聚合音源")
        XCTAssertTrue(audioManifest.providesAudioSource)
        XCTAssertFalse(audioManifest.providesCatalogData)
        XCTAssertTrue(audioManifest.isStandaloneAudioSource)

        let catalogOnlyJSON = """
        {
          "id": "spotify-catalog",
          "name": "Spotify",
          "version": "1.0.0",
          "sources": [{ "id": "sp", "requires": ["auth@1", "library@1", "search@1"] }]
        }
        """
        let catalogManifest = try JSONDecoder().decode(GlassExtensionManifest.self, from: Data(catalogOnlyJSON.utf8))
        XCTAssertEqual(catalogManifest.displayName, "Spotify")
        XCTAssertFalse(catalogManifest.providesAudioSource)
        XCTAssertTrue(catalogManifest.providesCatalogData)
        XCTAssertFalse(catalogManifest.isStandaloneAudioSource)
    }

    func testJavaScriptSandboxResolvesAsyncAudioPromiseAndBridgeAPIs() async throws {
        let manifestJSON = """
        {
          "id": "test-audio-ext",
          "name": "Test Audio",
          "version": "1.2.3",
          "main": "index.js",
          "sources": [{ "id": "test-src", "requires": ["playback.audio@1"] }]
        }
        """
        let scriptJS = """
        module.exports.activate = function(host) {
          host.storage.set('probeKey', 'ok-' + host.i18n.language());
          host.sources.register({
            id: 'test-src',
            capabilities: {
              'playback.audio@1': {
                async getAudioSource(item, quality) {
                  var hash = host.crypto.sha256(item.title || '');
                  var saved = host.storage.get('probeKey', '');
                  return {
                    url: 'https://cdn.example.com/audio/' + hash.slice(0, 8) + '.m4a',
                    format: 'm4a',
                    quality: quality || 'lossless',
                    channel: saved,
                    headers: { 'X-Ext-Test': '1' }
                  };
                }
              }
            }
          });
        };
        """
        let manifest = try JSONDecoder().decode(GlassExtensionManifest.self, from: Data(manifestJSON.utf8))
        let instance = GlassExtensionInstance(
            manifest: manifest,
            entries: ["index.js": Data(scriptJS.utf8)]
        )

        let track = Track(id: "spotify:123", title: "晴天", artist: "周杰伦", album: "叶惠美", duration: 269)
        let result = try await instance.resolveAudio(track: track, quality: "lossless")
        XCTAssertEqual(result.format, .aacMP4)
        XCTAssertEqual(result.qualityLabel, "lossless")
        XCTAssertEqual(result.channelLabel, "ok-zh-Hans")
        XCTAssertEqual(result.headers["X-Ext-Test"], "1")
        XCTAssertTrue(result.url.absoluteString.hasPrefix("https://cdn.example.com/audio/"))
    }

    @MainActor
    func testExtensionManagerInstallChecksumAndDualTrackIsolation() throws {
        let manifestJSON = """
        {
          "id": "ut-dual-track-ext",
          "name": "Dual Track Unit Test",
          "version": "0.1.0",
          "main": "index.js",
          "sources": [{ "id": "ut-src", "requires": ["auth@1", "playback.audio@1"] }]
        }
        """
        let scriptJS = "module.exports.activate = function(h) { h.sources.register({ id: 'ut-src', capabilities: {} }); };"
        let zip = makeZip(entries: [
            ("plugin.json", Data(manifestJSON.utf8), true),
            ("index.js", Data(scriptJS.utf8), true),
        ])
        let sha = GlassZipArchive.sha256Hex(of: zip)
        let manager = GlassExtensionManager.shared

        // Reject wrong checksum
        XCTAssertThrowsError(try manager.installFromArchiveData(zip, expectedSHA256: String(repeating: "0", count: 64)))

        // Accept valid checksum
        let record = try manager.installFromArchiveData(zip, expectedSHA256: sha)
        defer { manager.uninstall(id: record.id) }

        XCTAssertTrue(record.isCatalogEnabled)
        XCTAssertTrue(record.isAudioEnabled)

        // Independent toggling: turn off audio while keeping catalog enabled
        manager.setAudioEnabled(false, for: record.id)
        let updated = manager.installed.first { $0.id == record.id }
        XCTAssertEqual(updated?.isCatalogEnabled, true)
        XCTAssertEqual(updated?.isAudioEnabled, false)
    }
}

private extension Data {
    mutating func appendUInt16(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendUInt32(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
