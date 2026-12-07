import AVFoundation
import CoreMedia
import Foundation

extension SubtitleManager {
    nonisolated static func extractCuesFromLocalAsset(url: URL, optionIndex: Int) async -> [SubtitleCue] {
        let asset = AVURLAsset(url: url)
        let subtitleTracks = (try? await asset.loadTracks(withMediaType: .subtitle)) ?? []
        let textTracks = (try? await asset.loadTracks(withMediaType: .text)) ?? []
        let tracks = subtitleTracks + textTracks
        guard !tracks.isEmpty else { return [] }
        let safeIndex = min(max(0, optionIndex), tracks.count - 1)
        let targetTrack = tracks[safeIndex]

        guard let reader = try? AVAssetReader(asset: asset) else { return [] }
        let output = AVAssetReaderTrackOutput(track: targetTrack, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }

        var cues: [SubtitleCue] = []
        var nextID = 0
        while reader.status == .reading {
            guard let sample = output.copyNextSampleBuffer() else { break }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            let dur = CMSampleBufferGetDuration(sample)
            guard pts.isValid, pts.seconds.isFinite else { continue }
            let start = max(0, pts.seconds)
            let durationSec = (dur.isValid && dur.seconds.isFinite && dur.seconds > 0.05) ? dur.seconds : 3.0
            if let text = extractReadableText(from: sample), !text.isEmpty {
                cues.append(SubtitleCue(id: nextID, startTime: start, endTime: start + durationSec, text: text))
                nextID += 1
            }
        }
        return cues
    }

    nonisolated static func extractReadableText(from sample: CMSampleBuffer) -> String? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 2, length < 64 * 1024 else { return nil }
        var data = Data(count: length)
        let status = data.withUnsafeMutableBytes { raw -> OSStatus in
            guard let addr = raw.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: addr)
        }
        guard status == kCMBlockBufferNoErr else { return nil }

        // tx3g/3GPP timed text 前 2 字节为大端 UTF-8 长度
        let bytes = [UInt8](data)
        if bytes.count >= 2 {
            let declaredLen = (Int(bytes[0]) << 8) | Int(bytes[1])
            if declaredLen > 0 && declaredLen <= bytes.count - 2 {
                let slice = Data(bytes[2..<(2 + declaredLen)])
                if let text = String(data: slice, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !text.isEmpty {
                    return text
                }
            }
        }
        if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .controlCharacters.union(.whitespacesAndNewlines)),
           !text.isEmpty {
            return text
        }
        return nil
    }

    func attachLegibleOutputIfNeeded(to item: AVPlayerItem) {
        if let existing = activeLegibleOutput, item.outputs.contains(existing) {
            return
        }
        detachLegibleOutput()
        let output = AVPlayerItemLegibleOutput(mediaSubtypesForNativeRepresentation: [])
        output.suppressesPlayerRendering = true
        let bridge = LegibleOutputBridge { [weak self] lines in
            Task { @MainActor [weak self] in
                self?.embeddedLiveLines = lines
            }
        }
        output.setDelegate(bridge, queue: DispatchQueue.main)
        item.add(output)
        self.activeLegibleOutput = output
        self.legibleBridge = bridge
    }

    func detachLegibleOutput() {
        if let output = activeLegibleOutput {
            activePlayerItem?.remove(output)
        }
        activeLegibleOutput = nil
        legibleBridge = nil
    }
}
