import AVFoundation
import Foundation
import os
import QuartzCore
import simd

// MARK: - Ambient 6-Band Audio Spectrum & Breath Envelope Engine
//
// Feeds 6 smoothed frequency bands + energy + kick/melody onset pulses directly
// into the off-main Metal fluid backdrop with zero main-thread overhead and
// zero interference with AVPlayer's hardware audio decode pipeline.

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

final class AudioSpectrumEngine: Sendable {
    static let shared = AudioSpectrumEngine()

    private struct State: Sendable {
        var latestSnapshot: AudioSpectrumSnapshot = .zero
        var lastCallbackTime: CFTimeInterval = 0
        var fallbackIntensity: Float = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    private init() {}

    /// Resets transient spectrum energy and fallback breath intensity when switching tracks or pausing.
    func reset() {
        state.withLock { s in
            s.latestSnapshot = .zero
            s.lastCallbackTime = 0
            s.fallbackIntensity = 0
        }
    }

    /// Reads the latest spectrum snapshot for the Metal fluid shader.
    /// Automatically blends a smooth ambient breath envelope synced to playback state.
    func sample(isPlaying: Bool, time: Double) -> AudioSpectrumSnapshot {
        let now = CACurrentMediaTime()
        let (activeSnap, level): (AudioSpectrumSnapshot?, Float) = state.withLock { s in
            if isPlaying && s.latestSnapshot.isTapActive && (now - s.lastCallbackTime) < 0.35 {
                return (s.latestSnapshot, 1.0)
            }
            let target: Float = isPlaying ? 1.0 : 0.0
            s.fallbackIntensity += (target - s.fallbackIntensity) * 0.08
            return (nil, s.fallbackIntensity)
        }

        if let activeSnap {
            return activeSnap
        }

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

        var snap = AudioSpectrumSnapshot.zero
        snap.bandsLow = SIMD4<Float>(max(0, b0), max(0, b1), max(0, b2), max(0, b3))
        snap.bandsHigh = SIMD2<Float>(max(0, b4), max(0, b5))
        snap.energy = 0.26 * level
        snap.pulse = beatWave
        snap.melodyPulse = melodyWave * 0.7
        snap.melody = 0.22 * level
        snap.isTapActive = false
        return snap
    }

    /// Disabled by design: attaching an MTAudioProcessingTap to AVPlayerItem forces CoreAudio off
    /// the hardware decode path and causes audible crackling/tearing/static on progressive MP4 streams
    /// (both YouTube and Bilibili). `sample(isPlaying:time:)` seamlessly provides a smooth ambient
    /// rhythm envelope for the Metal fluid backdrop with zero audio pipeline interference.
    @MainActor
    static func attachTapIfSupported(
        to item: AVPlayerItem,
        source: AudioService.ResolvedSource,
        format: AudioStreamFormat,
        isDashProxied: Bool
    ) {
        // Intentionally no-op: keep AVPlayerItem on 100% pure hardware audio decode.
    }
}
