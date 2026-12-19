import AVFoundation
import AppCore
import Foundation

/// Opens the microphone and speaker the way a live conversation does, for
/// two seconds, and says what happened: whether it opened, whether echo
/// cancellation is on, how much audio arrived and how loud it was. Numbers
/// only; no audio is kept or sent. The app runs it when started with
/// `--diagnose-live-audio` and keeps the line in its own defaults.
public enum LiveAudioDiagnosis {
    public static let defaultsKey = "diagnostics.liveAudioProbe"

    public static func run() -> String {
        let live = LiveAudioEngine()
        let heard = HeardAudio()
        do {
            try live.start(inputRate: 24_000, outputRate: 24_000) { heard.add($0) }
        } catch {
            return "did not open: \(LiveAudioEngine.describe(error))"
        }
        Thread.sleep(forTimeInterval: 2.0)
        let h = heard.read()
        let line = "opened, echo cancellation \(live.echoCancelled ? "on" : "off"), \(h.bytes) bytes, peak \(h.peak)"
        live.stop()
        return line
    }

    public static func runAndRemember() {
        UserDefaults.standard.set(run(), forKey: defaultsKey)
        UserDefaults.standard.synchronize()
    }
}

/// Counts what the microphone delivered: bytes and the loudest sample.
final class HeardAudio: @unchecked Sendable {
    // @unchecked: every field is under `lock`.
    private let lock = NSLock()
    private var bytes = 0
    private var peak: Int16 = 0

    func add(_ pcm: Data) {
        let loudest = pcm.withUnsafeBytes { raw -> Int16 in
            raw.bindMemory(to: Int16.self).reduce(Int16(0)) { max($0, $1 == Int16.min ? Int16.max : abs($1)) }
        }
        lock.lock()
        bytes += pcm.count
        peak = max(peak, loudest)
        lock.unlock()
    }

    func read() -> (bytes: Int, peak: Int16) {
        lock.lock()
        defer { lock.unlock() }
        return (bytes, peak)
    }
}
