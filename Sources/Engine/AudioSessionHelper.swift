import AVFoundation
import Foundation

/// 统一封装播放音频会话配置与激活，避免各模块重复 `try?` 静默吞错。
enum AudioSessionHelper {
    /// 配置 `.playback / .moviePlayback` 并激活音频会话；失败时写入黑匣子及可选日志回调。
    @discardableResult
    static func activateMoviePlayback(
        context: String,
        onLog: ((String) -> Void)? = nil
    ) -> Bool {
        let session = AVAudioSession.sharedInstance()
        var categorySucceeded = true
        do {
            try session.setCategory(.playback, mode: .moviePlayback)
        } catch {
            categorySucceeded = false
            let msg = "[audio-session][\(context)] setCategory(.playback, .moviePlayback) 失败: \(error.localizedDescription)"
            CrashBlackboxRecorder.shared.record(category: "audio_session", message: msg)
            onLog?(msg)
        }

        do {
            try session.setActive(true)
            return categorySucceeded
        } catch {
            let msg = "[audio-session][\(context)] setActive(true) 失败: \(error.localizedDescription)"
            CrashBlackboxRecorder.shared.record(category: "audio_session", message: msg)
            onLog?(msg)
            return false
        }
    }
}
