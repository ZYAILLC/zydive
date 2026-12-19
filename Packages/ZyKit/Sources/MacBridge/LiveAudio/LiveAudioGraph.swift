// Portions derived from Freefall (MIT). See NOTICE.
import AVFoundation
import Foundation

/// The parts of an audio engine a live conversation uses: one voice player
/// on the output and a tap on the microphone, in the same engine so echo
/// cancellation hears what is played.
///
/// `DeviceAudioGraph` is `AVAudioEngine` on the real microphone and
/// speaker. Tests use an offline engine (no device) or a recording fake.
/// Calls come from `LiveAudioEngine` under its lock, one at a time.
public protocol LiveAudioGraph: AnyObject, Sendable {
    /// Connects the voice player to the output at `playerFormat`, turns on
    /// echo cancellation when `voiceProcessing`, and returns the format the
    /// microphone tap must use; nil when this graph has no microphone.
    func prepare(playerFormat: AVAudioFormat, voiceProcessing: Bool) throws -> AVAudioFormat?

    func installInputTap(format: AVAudioFormat, _ block: @escaping @Sendable (AVAudioPCMBuffer) -> Void)
    func removeInputTap()
    var inputTapInstalled: Bool { get }

    /// Starts the engine and the voice player.
    func start() throws
    /// Stops the engine (and with it the microphone and the speaker).
    func stop()
    var isRunning: Bool { get }

    /// Queues a buffer on the voice player. `done` runs, on any thread,
    /// once it played or was dropped.
    func schedule(_ buffer: AVAudioPCMBuffer, done: @escaping @Sendable () -> Void)
    /// Drops everything queued on the voice player at once; it stays ready
    /// for what comes next.
    func flushPlayer()

    /// After a start with voice processing failed: turns it off again, so a
    /// new graph without it can open the microphone.
    func giveUpVoiceProcessing()
}

extension LiveAudioGraph {
    public func giveUpVoiceProcessing() {}
}

/// `AVAudioEngine` on the system's default microphone and speaker, with
/// the system's voice processing (echo cancellation) on the input.
public final class DeviceAudioGraph: LiveAudioGraph, @unchecked Sendable {
    // @unchecked: used only by `LiveAudioEngine`, under its lock.
    let engine = AVAudioEngine()
    let voice = LiveVoicePlayer()
    public private(set) var inputTapInstalled = false

    public init() {}

    public func prepare(playerFormat: AVAudioFormat, voiceProcessing: Bool) throws -> AVAudioFormat? {
        let input = engine.inputNode
        if voiceProcessing {
            // Before connecting anything: it changes the input's format.
            try input.setVoiceProcessingEnabled(true)
            // Other apps' sound stays as loud as it can.
            input.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                enableAdvancedDucking: false, duckingLevel: .min)
            // With voice processing on, the output node reports no format on
            // its output side, and the engine's own link from the mixer to
            // it then fails to start (-10875). Its input side has the real
            // format: join the mixer to it with that.
            let out = engine.outputNode.inputFormat(forBus: 0)
            if out.sampleRate > 0, out.channelCount > 0 {
                engine.connect(engine.mainMixerNode, to: engine.outputNode, format: out)
            }
        }
        engine.attach(voice.node)
        engine.connect(voice.node, to: engine.mainMixerNode, format: playerFormat)
        let node = input.outputFormat(forBus: 0)
        // With voice processing the node's own format is the processed one;
        // the hardware's would not match it.
        return voiceProcessing ? node : MicTap.tapFormat(hardware: input.inputFormat(forBus: 0), node: node)
    }

    public func installInputTap(format: AVAudioFormat, _ block: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in block(buffer) }
        inputTapInstalled = true
    }

    public func removeInputTap() {
        guard inputTapInstalled else { return }
        engine.inputNode.removeTap(onBus: 0)
        inputTapInstalled = false
    }

    public func start() throws {
        engine.prepare()
        try engine.start()
        voice.start()
    }

    public func stop() {
        voice.stop()
        engine.stop()
    }

    public func giveUpVoiceProcessing() {
        try? engine.inputNode.setVoiceProcessingEnabled(false)
        engine.reset()
    }

    public var isRunning: Bool { engine.isRunning }

    public func schedule(_ buffer: AVAudioPCMBuffer, done: @escaping @Sendable () -> Void) {
        voice.schedule(buffer, done: done)
    }

    public func flushPlayer() { voice.flush() }
}

/// The model's voice on an `AVAudioPlayerNode`, with the flush barge-in
/// needs. Used by `DeviceAudioGraph`, under `LiveAudioEngine`'s lock.
public final class LiveVoicePlayer: @unchecked Sendable {
    // @unchecked: called under the owner's lock only.
    public let node = AVAudioPlayerNode()
    private var restart = false

    public init() {}

    public func start() { node.play() }

    public func stop() {
        node.stop()
        restart = false
    }

    public func schedule(_ buffer: AVAudioPCMBuffer, done: @escaping @Sendable () -> Void) {
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { _ in done() }
        if restart {
            restart = false
            node.play()
        }
    }

    /// Drops everything queued at once. A stopped player starts again with
    /// the next buffer: started before it has one, it stays silent
    /// (measured with an offline engine).
    public func flush() {
        node.stop()
        restart = true
    }
}
