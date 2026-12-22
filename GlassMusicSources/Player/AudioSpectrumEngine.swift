import Accelerate
import AVFoundation
import Foundation
import MediaToolbox
import os
import simd

// MARK: - Real-Time 6-Band Audio Spectrum & Onset Envelope Engine
//
// Uses MTAudioProcessingTap + vDSP FFT on non-HLS AVPlayerItems to feed
// 6 smoothed frequency bands + energy + kick/melody onset pulses directly
// into the off-main Metal fluid backdrop with zero main-thread overhead.
// Gracefully falls back to a subtle playback-synced ambient breath envelope
// on HLS / AirPlay / restricted streams where AVPlayer does not invoke taps.

struct AudioSpectrumSnapshot: Sendable {
    var bandsLow: SIMD4<Float> = .zero      // Sub-bass, Bass, Low-Mid, Mid
    var bandsHigh: SIMD2<Float> = .zero     // Upper-Mid, Presence/Air
    var energy: Float = 0
    var pulse: Float = 0                    // Kick / low-end onset pulse
    var melodyPulse: Float = 0              // Mid/high melodic onset pulse
    var melody: Float = 0                   // Smoothed mid/high melodic energy
    var isTapActive: Bool = false

    static let zero = AudioSpectrumSnapshot()
}

final class AudioSpectrumEngine: @unchecked Sendable {
    static let shared = AudioSpectrumEngine()

    private let fftSize = 512
    private let log2n: vDSP_Length = 9 // 2^9 = 512
    private let fftSetup: FFTSetup?
    private var window: [Float]

    // Pre-allocated scratch buffers used strictly inside the audio tap callback (zero heap allocs per callback).
    private var monoSamples: [Float]
    private var realBuf: [Float]
    private var imagBuf: [Float]
    private var magnitudes: [Float]

    // Smoothed envelope state (audio callback thread only).
    private var smoothBands: [Float] = [0, 0, 0, 0, 0, 0]
    private var prevLowEnergy: Float = 0
    private var prevMidEnergy: Float = 0
    private var smoothEnergy: Float = 0
    private var smoothPulse: Float = 0
    private var smoothMelodyPulse: Float = 0
    private var smoothMelody: Float = 0

    // Lock-protected snapshot read by the Metal background render worker.
    private var lock = os_unfair_lock_s()
    private var latestSnapshot = AudioSpectrumSnapshot.zero
    private var lastCallbackTime: CFTimeInterval = 0

    // Fallback synthesis smoothing state (render worker thread).
    private var fallbackLock = os_unfair_lock_s()
    private var fallbackIntensity: Float = 0

    private init() {
        self.fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        var hann = [Float](repeating: 0, count: 512)
        vDSP_hann_window(&hann, vDSP_Length(512), Int32(vDSP_HANN_NORM))
        self.window = hann
        self.monoSamples = [Float](repeating: 0, count: 512)
        self.realBuf = [Float](repeating: 0, count: 256)
        self.imagBuf = [Float](repeating: 0, count: 256)
        self.magnitudes = [Float](repeating: 0, count: 256)
    }

    deinit {
        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
        }
    }

    /// Resets transient spectrum energy when switching tracks or pausing.
    func reset() {
        os_unfair_lock_lock(&lock)
        latestSnapshot = .zero
        lastCallbackTime = 0
        os_unfair_lock_unlock(&lock)
    }

    /// Reads the latest real-time spectrum snapshot for the Metal fluid shader.
    /// Automatically blends to a gentle organic idle/playback breath if no tap frames arrived recently.
    func sample(isPlaying: Bool, time: Double) -> AudioSpectrumSnapshot {
        let now = CACurrentMediaTime()
        os_unfair_lock_lock(&lock)
        var snap = latestSnapshot
        let age = now - lastCallbackTime
        os_unfair_lock_unlock(&lock)

        if isPlaying && snap.isTapActive && age < 0.35 {
            return snap
        }

        // Smooth decay or gentle fallback envelope for HLS / AirPlay streams.
        os_unfair_lock_lock(&fallbackLock)
        let target: Float = isPlaying ? 1.0 : 0.0
        fallbackIntensity += (target - fallbackIntensity) * 0.08
        let level = fallbackIntensity
        os_unfair_lock_unlock(&fallbackLock)

        guard level > 0.002 else { return .zero }

        let t = Float(time)
        let b0 = (0.28 + 0.16 * sinf(t * 1.45) * sinf(t * 0.72)) * level
        let b1 = (0.24 + 0.14 * sinf(t * 1.90 + 1.1)) * level
        let b2 = (0.20 + 0.12 * cosf(t * 2.25 + 0.6)) * level
        let b3 = (0.18 + 0.11 * sinf(t * 2.70 + 2.3)) * level
        let b4 = (0.15 + 0.10 * cosf(t * 3.10 + 1.8)) * level
        let b5 = (0.12 + 0.08 * sinf(t * 3.60 + 0.4)) * level
        let beatWave = max(0, sinf(t * 2.15)) * max(0, sinf(t * 2.15)) * 0.24 * level
        let melodyWave = max(0, cosf(t * 1.65 + 0.9)) * 0.22 * level

        snap.bandsLow = SIMD4<Float>(max(0, b0), max(0, b1), max(0, b2), max(0, b3))
        snap.bandsHigh = SIMD2<Float>(max(0, b4), max(0, b5))
        snap.energy = 0.26 * level
        snap.pulse = beatWave
        snap.melodyPulse = melodyWave * 0.7
        snap.melody = 0.22 * level
        snap.isTapActive = false
        return snap
    }

    /// Asynchronously attaches an MTAudioProcessingTap to a non-HLS AVPlayerItem when safe.
    /// Never throws or blocks playback; silently skips HLS and unsupported custom resource loaders.
    static func attachTapIfSupported(
        to item: AVPlayerItem,
        format: AudioStreamFormat,
        isDashProxied: Bool
    ) {
        // HLS streams do not support MTAudioProcessingTap and custom DASH loaders are safest untouched.
        guard format != .hls, !isDashProxied else { return }
        let asset = item.asset
        Task.detached(priority: .utility) {
            guard let audioTracks = try? await asset.loadTracks(withMediaType: .audio),
                  let track = audioTracks.first else {
                return
            }
            guard let mix = AudioSpectrumEngine.shared.makeAudioMix(for: track) else { return }
            await MainActor.run {
                if item.status != .failed {
                    item.audioMix = mix
                }
            }
        }
    }

    private func makeAudioMix(for track: AVAssetTrack) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(self).toOpaque(),
            init: { _, clientInfo, tapStorageOut in
                tapStorageOut.pointee = clientInfo
            },
            finalize: { _ in },
            prepare: { _, _, _ in },
            unprepare: { _ in },
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap,
                    numberFrames,
                    bufferListInOut,
                    flagsOut,
                    nil,
                    numberFramesOut
                )
                guard status == noErr, numberFramesOut.pointee > 0 else { return }
                let storage = MTAudioProcessingTapGetStorage(tap)
                let engine = Unmanaged<AudioSpectrumEngine>.fromOpaque(storage).takeUnretainedValue()
                engine.processAudioBuffers(bufferListInOut, frameCount: Int(numberFramesOut.pointee))
            }
        )

        var tapRef: Unmanaged<MTAudioProcessingTap>?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tapRef
        )
        guard status == noErr, let tap = tapRef?.takeRetainedValue() else { return nil }

        let inputParams = AVMutableAudioMixInputParameters(track: track)
        inputParams.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [inputParams]
        return mix
    }

    /// Runs on CoreAudio render thread: zero allocations, 512-pt real FFT -> 6 log bands + onset pulses.
    private func processAudioBuffers(_ bufferList: UnsafeMutablePointer<AudioBufferList>, frameCount: Int) {
        guard let setup = fftSetup else { return }
        let abl = UnsafeMutableAudioBufferListPointer(bufferList)
        guard let firstBuf = abl.first, let rawData = firstBuf.mData else { return }

        let count = min(frameCount, fftSize)
        let samplesPtr = rawData.assumingMemoryBound(to: Float.self)
        let stride = max(1, Int(firstBuf.mNumberChannels))

        // Downmix/copy into monoSamples and zero-pad remainder.
        if stride == 1 {
            for i in 0..<count {
                monoSamples[i] = samplesPtr[i] * window[i]
            }
        } else {
            for i in 0..<count {
                monoSamples[i] = samplesPtr[i * stride] * window[i]
            }
        }
        if count < fftSize {
            for i in count..<fftSize {
                monoSamples[i] = 0
            }
        }

        let halfN = fftSize / 2
        realBuf.withUnsafeMutableBufferPointer { realPtr in
            imagBuf.withUnsafeMutableBufferPointer { imagPtr in
                guard let rBase = realPtr.baseAddress, let iBase = imagPtr.baseAddress else { return }
                var split = DSPSplitComplex(realp: rBase, imagp: iBase)
                monoSamples.withUnsafeBufferPointer { monoPtr in
                    monoPtr.baseAddress?.withMemoryRebound(to: DSPComplex.self, capacity: halfN) { complexPtr in
                        vDSP_ctoz(complexPtr, 2, &split, 1, vDSP_Length(halfN))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(halfN))
            }
        }

        // 6 logarithmically spaced bins for 44.1/48kHz @ 512-pt FFT (~86 Hz / bin):
        // B0: 1..2 (sub-bass), B1: 3..5 (bass), B2: 6..12 (low-mid),
        // B3: 13..28 (mid), B4: 29..68 (upper-mid), B5: 69..160 (presence/air)
        let ranges: [(Int, Int)] = [(1, 2), (3, 5), (6, 12), (13, 28), (29, 68), (69, 160)]
        let gains: [Float] = [0.22, 0.28, 0.34, 0.42, 0.52, 0.65]

        var rawBands: [Float] = [0, 0, 0, 0, 0, 0]
        for idx in 0..<6 {
            let (lo, hi) = ranges[idx]
            var sum: Float = 0
            for b in lo...min(hi, halfN - 1) {
                sum += magnitudes[b]
            }
            let avg = sum / Float(max(1, hi - lo + 1))
            // Soft log compression to [0, 1]
            let db = log1pf(sqrtf(max(0, avg)) * gains[idx]) / 2.6
            rawBands[idx] = min(1.0, max(0.0, db))
            let attack: Float = rawBands[idx] > smoothBands[idx] ? 0.36 : 0.14
            smoothBands[idx] += (rawBands[idx] - smoothBands[idx]) * attack
        }

        let lowNow = rawBands[0] * 0.6 + rawBands[1] * 0.4
        let midNow = rawBands[2] * 0.35 + rawBands[3] * 0.40 + rawBands[4] * 0.25
        let kickDelta = max(0, lowNow - prevLowEnergy - 0.04) * 2.8
        let melodyDelta = max(0, midNow - prevMidEnergy - 0.03) * 2.4
        prevLowEnergy = prevLowEnergy * 0.72 + lowNow * 0.28
        prevMidEnergy = prevMidEnergy * 0.75 + midNow * 0.25

        let avgEnergy = (smoothBands[0] + smoothBands[1] + smoothBands[2] + smoothBands[3] + smoothBands[4] + smoothBands[5]) / 6.0
        smoothEnergy += (avgEnergy - smoothEnergy) * 0.12
        smoothPulse = max(smoothPulse * 0.82, min(1.0, kickDelta))
        smoothMelodyPulse = max(smoothMelodyPulse * 0.84, min(1.0, melodyDelta))
        smoothMelody += (midNow - smoothMelody) * 0.16

        let snapshot = AudioSpectrumSnapshot(
            bandsLow: SIMD4<Float>(smoothBands[0], smoothBands[1], smoothBands[2], smoothBands[3]),
            bandsHigh: SIMD2<Float>(smoothBands[4], smoothBands[5]),
            energy: smoothEnergy,
            pulse: smoothPulse,
            melodyPulse: smoothMelodyPulse,
            melody: smoothMelody,
            isTapActive: true
        )

        let now = CACurrentMediaTime()
        os_unfair_lock_lock(&lock)
        latestSnapshot = snapshot
        lastCallbackTime = now
        os_unfair_lock_unlock(&lock)
    }
}
