import Foundation
import Synchronization

@testable import MacBridge

/// A speech output that makes no sound: it records what it was asked to
/// read and when it was told to stop. The test ends an utterance with
/// `finishCurrent()`; a stop ends the running ones later on another thread,
/// as the real output does.
final class RecordingSpeechOutput: SpeechOutput {
    private struct State {
        var spoken: [Utterance] = []
        var running: [(id: UInt64, ended: @Sendable (UInt64, Bool) -> Void)] = []
        var stopTimes: [UInt64] = []
        var beforeVoices: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())
    private let log: CallLog?
    let installed: [SpeechVoice]
    let defaults: [String: String]

    init(voices: [SpeechVoice] = TestVoices.all, defaults: [String: String] = TestVoices.defaults, log: CallLog? = nil) {
        installed = voices
        self.defaults = defaults
        self.log = log
    }

    func voices() -> [SpeechVoice] {
        let hook = state.withLock { $0.beforeVoices }
        hook?()
        return installed
    }

    func defaultVoice(for language: String) -> String? { defaults[SpokenLanguage.speechLocale(for: language)] }

    func speak(_ utterance: Utterance, ended: @escaping @Sendable (UInt64, Bool) -> Void) {
        state.withLock { s in
            s.spoken.append(utterance)
            s.running.append((utterance.id, ended))
        }
        log?.add("speech.speak")
    }

    func stopNow() {
        let now = DispatchTime.now().uptimeNanoseconds
        let running = state.withLock { s -> [(id: UInt64, ended: @Sendable (UInt64, Bool) -> Void)] in
            s.stopTimes.append(now)
            defer { s.running = [] }
            return s.running
        }
        log?.add("speech.stop")
        for r in running { DispatchQueue.global().async { r.ended(r.id, false) } }
    }

    /// The oldest running utterance was read to the end.
    func finishCurrent() {
        let first = state.withLock { s -> (id: UInt64, ended: @Sendable (UInt64, Bool) -> Void)? in
            s.running.isEmpty ? nil : s.running.removeFirst()
        }
        first.map { $0.ended($0.id, true) }
    }

    /// Runs `hook` inside the next `voices()` calls (while a text is being prepared).
    func onVoices(_ hook: @escaping @Sendable () -> Void) { state.withLock { $0.beforeVoices = hook } }

    var spoken: [Utterance] { state.withLock { $0.spoken } }
    var texts: [String] { spoken.map(\.text) }
    var stops: Int { state.withLock { $0.stopTimes.count } }
    var lastStopTime: UInt64? { state.withLock { $0.stopTimes.last } }
    var isRunning: Bool { state.withLock { !$0.running.isEmpty } }
}

/// A small voice list like a Mac's: default-quality voices, one premium,
/// one joke voice.
enum TestVoices {
    static let samantha = SpeechVoice(identifier: "voice.en-US.Samantha", name: "Samantha", language: "en-US")
    static let daniel = SpeechVoice(identifier: "voice.en-GB.Daniel", name: "Daniel", language: "en-GB")
    static let bells = SpeechVoice(
        identifier: "voice.en-US.Bells", name: "Bells", language: "en-US", quality: 3, isNovelty: true)
    static let tingting = SpeechVoice(identifier: "voice.zh-CN.Tingting", name: "Tingting", language: "zh-CN")
    static let eddyCN = SpeechVoice(identifier: "voice.zh-CN.Eddy", name: "Eddy", language: "zh-CN")
    static let meijia = SpeechVoice(identifier: "voice.zh-TW.Meijia", name: "Meijia", language: "zh-TW")
    static let kyoko = SpeechVoice(identifier: "voice.ja-JP.Kyoko", name: "Kyoko", language: "ja-JP")
    static let all = [samantha, daniel, bells, tingting, eddyCN, meijia, kyoko]
    static let defaults = [
        "en": daniel.identifier, "en-US": samantha.identifier, "zh-CN": tingting.identifier,
        "zh-TW": meijia.identifier, "ja": kyoko.identifier,
    ]
}

/// Waits on real time (polling) until `condition` holds or `seconds` pass.
func pollUntil(seconds: Double, _ condition: () -> Bool) async -> Bool {
    let end = DispatchTime.now().uptimeNanoseconds + UInt64(seconds * 1e9)
    while DispatchTime.now().uptimeNanoseconds < end {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return condition()
}

/// Milliseconds between two `DispatchTime` readings.
func elapsedMs(from start: UInt64, to end: UInt64) -> Double {
    end > start ? Double(end - start) / 1e6 : 0
}

/// The middle value (the upper one of an even count).
func middleValue(_ xs: [Double]) -> Double {
    guard !xs.isEmpty else { return 0 }
    return xs.sorted()[xs.count / 2]
}
