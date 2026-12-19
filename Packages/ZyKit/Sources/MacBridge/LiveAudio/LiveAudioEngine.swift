// Portions derived from Freefall (MIT). See NOTICE.
import AVFoundation
import AppCore
import Foundation
import Synchronization
import os

public enum LiveAudioError: Error, Equatable, Sendable {
    /// A sample rate no audio format can be made for.
    case badFormat
}

/// The microphone and the speaker of a live conversation in one audio
/// graph (`LiveAudioGraph`): the microphone converted to the vendor's rate,
/// the model's voice queued on a player, echo cancellation on.
///
/// - Barge-in: `interrupt()` drops everything queued on the player at once.
/// - `stop()` removes the microphone tap and stops the engine before it
///   returns; no audio is delivered after that. A new `start()` builds a
///   new graph.
/// - Audio stays in memory.
public final class LiveAudioEngine: LiveAudioPort, @unchecked Sendable {
    // @unchecked: every graph call and the fields below are under `lock`.
    private let lock = NSLock()
    private let makeGraph: @Sendable () -> any LiveAudioGraph
    private let voiceProcessing: Bool
    private var graph: (any LiveAudioGraph)?
    private var running = false
    private var tap: TapProcessor?
    private var playerFormat: AVAudioFormat?
    /// Muted: the microphone stays open (echo cancellation keeps working)
    /// and what it hears goes nowhere.
    private let mute = MuteSwitch()

    /// Whether the microphone's audio is being dropped.
    public var isMuted: Bool {
        get { mute.isOn }
        set { mute.isOn = newValue }
    }
    /// Voice pieces queued and not played yet, and the player generation
    /// they belong to. Separate from `lock`: the player's completion
    /// handlers may run while `lock` is held (during a flush).
    private let queue = VoiceQueue()

    /// - Parameters:
    ///   - voiceProcessing: the system's echo cancellation on the input, so
    ///     the model's voice from the speakers is not taken for the user.
    ///   - graph: makes the graph for each start (the device by default).
    ///   - plainRetryDelay: seconds to wait after a failed start with voice
    ///     processing before the start without it; right after the failure
    ///     the system still reports a wrong input format.
    public init(
        voiceProcessing: Bool = true, plainRetryDelay: Double = 1.0,
        graph: @escaping @Sendable () -> any LiveAudioGraph = { DeviceAudioGraph() }
    ) {
        self.voiceProcessing = voiceProcessing
        self.plainRetryDelay = plainRetryDelay
        makeGraph = graph
    }

    private let plainRetryDelay: Double
    /// The graph of a failed try, kept until the next one replaces it.
    private var failed: (any LiveAudioGraph)?

    public func start(inputRate: Int, outputRate: Int, onAudio: @escaping @Sendable (Data) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return }
        guard outputRate > 0, inputRate > 0,
            let player = AVAudioFormat(standardFormatWithSampleRate: Double(outputRate), channels: 1)
        else { throw LiveAudioError.badFormat }
        do {
            try attempt(player: player, inputRate: inputRate, voiceProcessing: voiceProcessing, onAudio: onAudio)
        } catch let first {
            Self.log.error("live microphone did not open (echo cancellation \(self.voiceProcessing ? "on" : "off", privacy: .public)): \(Self.describe(first), privacy: .public)")
            // Echo cancellation fails on some devices and setups: the plain
            // microphone still works there (headphones keep the model's
            // voice out of it).
            guard voiceProcessing else {
                Self.remember(["with echo cancellation off: " + Self.describe(first)])
                throw first
            }
            failed?.giveUpVoiceProcessing()
            failed = nil
            if plainRetryDelay > 0 { Thread.sleep(forTimeInterval: plainRetryDelay) }
            do {
                try attempt(player: player, inputRate: inputRate, voiceProcessing: false, onAudio: onAudio)
            } catch {
                Self.log.error("live microphone did not open without echo cancellation either: \(Self.describe(error), privacy: .public)")
                Self.remember([
                    "with echo cancellation: " + Self.describe(first), "without: " + Self.describe(error),
                ])
                throw first
            }
            Self.log.notice("live microphone opened without echo cancellation")
            Self.remember(["with echo cancellation: " + Self.describe(first), "without: opened"])
        }
    }

    /// Whether the open microphone has the system's echo cancellation.
    public var echoCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running && cancelsEcho
    }
    private var cancelsEcho = false

    static let log = Logger(subsystem: Brand.bundleID, category: "live-audio")

    /// The latest failure to open the microphone, kept in the app's own
    /// defaults for the diagnostics report: error domains, codes and the
    /// system's wording only, never audio.
    public static let failureDefaultsKey = "diagnostics.liveMicrophoneFailure"

    static func remember(_ lines: [String]) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        UserDefaults.standard.set(([stamp] + lines).joined(separator: "\n"), forKey: failureDefaultsKey)
    }

    /// The error's domain and code (and what it says), for the log.
    static func describe(_ error: any Error) -> String {
        let e = error as NSError
        return "\(e.domain) \(e.code): \(e.localizedDescription)"
    }

    /// One try at opening the graph; on failure nothing is left running.
    private func attempt(
        player: AVAudioFormat, inputRate: Int, voiceProcessing: Bool, onAudio: @escaping @Sendable (Data) -> Void
    ) throws {
        let graph = makeGraph()
        self.graph = graph
        let micFormat: AVAudioFormat?
        do {
            micFormat = try graph.prepare(playerFormat: player, voiceProcessing: voiceProcessing)
        } catch {
            graph.stop()
            self.graph = nil
            failed = graph
            throw error
        }
        var tap: TapProcessor?
        if let micFormat {
            // With voice processing the input has several channels and the
            // cleaned voice is the first.
            guard
                let converter = PCMConverter(
                    toCaptureFrom: micFormat, sampleRate: Double(inputRate), firstChannelOnly: voiceProcessing)
            else {
                graph.stop()
                self.graph = nil
                failed = graph
                Self.log.error("live microphone format cannot be converted: \(micFormat.description, privacy: .public)")
                throw MicrophoneError.unsupportedFormat
            }
            let mute = self.mute
            let t = TapProcessor(converter: converter) { chunk in
                if !mute.isOn { onAudio(PCM16.data(chunk.samples)) }
            }
            graph.installInputTap(format: micFormat) { t.handle($0) }
            tap = t
        }
        do {
            try graph.start()
        } catch {
            // Left in place, the tap would make the next start install a
            // second one on the same bus, which AVAudioEngine does not survive.
            graph.removeInputTap()
            graph.stop()
            tap?.close()
            self.graph = nil
            failed = graph
            throw error
        }
        self.tap = tap
        playerFormat = player
        cancelsEcho = voiceProcessing
        queue.withLock { $0.count = 0 }
        running = true
    }

    public func play(_ pcm: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard running, let graph, let format = playerFormat, let buffer = PCM16.floatBuffer(pcm, format: format) else {
            return
        }
        let generation = queue.withLock { q -> Int in
            q.count += 1
            return q.generation
        }
        graph.schedule(buffer) { [queue] in
            queue.withLock { q in
                if q.generation == generation, q.count > 0 { q.count -= 1 }
            }
        }
    }

    public func interrupt() {
        lock.lock()
        defer { lock.unlock() }
        queue.withLock { q in
            q.generation &+= 1
            q.count = 0
        }
        guard running else { return }
        graph?.flushPlayer()
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard running, let graph else { return }
        running = false
        graph.removeInputTap()
        graph.stop()
        tap?.close()
        tap = nil
        queue.withLock { q in
            q.generation &+= 1
            q.count = 0
        }
    }

    public var microphoneOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let graph else { return false }
        return graph.isRunning || graph.inputTapInstalled
    }

    /// Voice pieces queued and not yet played.
    public var queuedPieces: Int { queue.withLock { $0.count } }
}

/// Voice pieces queued and not played yet, and the player generation they
/// belong to; a flush starts a new generation.
final class VoiceQueue: Sendable {
    private let state = Mutex<(count: Int, generation: Int)>((0, 0))

    func withLock<R: Sendable>(_ body: (inout (count: Int, generation: Int)) -> R) -> R {
        state.withLock { body(&$0) }
    }
}

/// Mono 16-bit little-endian PCM, as realtime vendors send and take it.
public enum PCM16 {
    public static func data(_ samples: [Int16]) -> Data {
        var out = Data(count: samples.count * 2)
        out.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: Int16.self)
            for (i, s) in samples.enumerated() { p[i] = s.littleEndian }
        }
        return out
    }

    public static func samples(_ data: Data) -> [Int16] {
        let n = data.count / 2
        var out = [Int16](repeating: 0, count: n)
        data.withUnsafeBytes { raw in
            for i in 0..<n {
                out[i] = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
            }
        }
        return out
    }

    /// A float buffer in `format` (mono, non-interleaved float) holding `data`.
    public static func floatBuffer(_ data: Data, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let samples = samples(data)
        guard !samples.isEmpty,
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
            let out = buffer.floatChannelData
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        for (i, s) in samples.enumerated() { out[0][i] = Float(s) / 32768 }
        return buffer
    }
}

/// The mute flag, read on the microphone's thread.
final class MuteSwitch: @unchecked Sendable {
    // @unchecked: `on` is under `lock`.
    private let lock = NSLock()
    private var on = false

    var isOn: Bool {
        get { lock.withLock { on } }
        set { lock.withLock { on = newValue } }
    }
}
