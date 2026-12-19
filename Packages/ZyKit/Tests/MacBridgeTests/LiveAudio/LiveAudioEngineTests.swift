import AVFoundation
import CoreAudio
import Foundation
import Synchronization
import Testing
import TestSupport

@testable import MacBridge

/// A graph without any device: the microphone is fed by hand, the player
/// records what was queued, and the state of the tap and the engine can be
/// read like AVAudioEngine's. Installing a second tap on the input is
/// recorded (AVAudioEngine raises an exception there).
final class RecordingGraph: LiveAudioGraph, @unchecked Sendable {
    struct State {
        var voiceProcessing: Bool?
        var tap: (@Sendable (AVAudioPCMBuffer) -> Void)?
        var doubleTaps = 0
        var running = false
        var scheduled: [(frames: Int, done: @Sendable () -> Void)] = []
        var flushes = 0
        var starts = 0
        var stops = 0
    }

    private let lock = NSLock()
    private var s = State()
    let micFormat: AVAudioFormat?
    let failStart: Bool
    let failVoiceProcessing: Bool

    struct StartFailed: Error {}
    struct VoiceProcessingFailed: Error {}

    init(
        micFormat: AVAudioFormat? = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1), failStart: Bool = false,
        failVoiceProcessing: Bool = false
    ) {
        self.micFormat = micFormat
        self.failStart = failStart
        self.failVoiceProcessing = failVoiceProcessing
    }

    func read<R>(_ body: (State) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(s)
    }

    func prepare(playerFormat: AVAudioFormat, voiceProcessing: Bool) throws -> AVAudioFormat? {
        lock.withLock { s.voiceProcessing = voiceProcessing }
        if voiceProcessing, failVoiceProcessing { throw VoiceProcessingFailed() }
        return micFormat
    }

    func installInputTap(format: AVAudioFormat, _ block: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        lock.withLock {
            if s.tap != nil { s.doubleTaps += 1 }
            s.tap = block
        }
    }

    func removeInputTap() { lock.withLock { s.tap = nil } }
    var inputTapInstalled: Bool { lock.withLock { s.tap != nil } }

    func start() throws {
        try lock.withLock {
            s.starts += 1
            if failStart { throw StartFailed() }
            s.running = true
        }
    }

    func stop() {
        lock.withLock {
            s.stops += 1
            s.running = false
        }
    }

    var isRunning: Bool { lock.withLock { s.running } }

    func schedule(_ buffer: AVAudioPCMBuffer, done: @escaping @Sendable () -> Void) {
        lock.withLock { s.scheduled.append((Int(buffer.frameLength), done)) }
    }

    /// Like `AVAudioPlayerNode.stop()`: every queued buffer is dropped and
    /// its completion runs, here while the caller still holds its own lock.
    func flushPlayer() {
        let dropped = lock.withLock { () -> [@Sendable () -> Void] in
            s.flushes += 1
            defer { s.scheduled.removeAll() }
            return s.scheduled.map(\.done)
        }
        for d in dropped { d() }
    }

    /// The microphone hears `buffer` (as the tap would on the audio thread).
    func hear(_ buffer: AVAudioPCMBuffer) {
        let tap = lock.withLock { s.tap }
        tap?(buffer)
    }

    /// The oldest queued buffer finished playing.
    func playOne() {
        let done = lock.withLock { () -> (@Sendable () -> Void)? in
            s.scheduled.isEmpty ? nil : s.scheduled.removeFirst().done
        }
        done?()
    }
}

/// A sine tone in the microphone's format.
func tone(_ format: AVAudioFormat, seconds: Double, hz: Double = 440, amplitude: Float = 0.5) -> AVAudioPCMBuffer {
    let n = AVAudioFrameCount(format.sampleRate * seconds)
    let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: n)!
    b.frameLength = n
    for i in 0..<Int(n) {
        b.floatChannelData![0][i] = amplitude * Float(sin(2 * Double.pi * hz * Double(i) / format.sampleRate))
    }
    return b
}

/// PCM16 of a tone, as a vendor sends the model's voice.
func voice(seconds: Double, rate: Double) -> Data {
    let n = Int(rate * seconds)
    return PCM16.data((0..<n).map { Int16(12_000 * sin(2 * Double.pi * 300 * Double($0) / rate)) })
}

@Suite struct LiveAudioEngineTests {
    final class Sink: Sendable {
        let pieces = Mutex<[Data]>([])
        var bytes: Int { pieces.withLock { $0.reduce(0) { $0 + $1.count } } }
        var count: Int { pieces.withLock { $0.count } }
    }

    @Test func theMicrophoneReachesTheVendorAtItsRateWithEchoCancellationOn() throws {
        let graph = RecordingGraph()
        let engine = LiveAudioEngine(graph: { graph })
        let sink = Sink()
        try engine.start(inputRate: 24_000, outputRate: 24_000) { d in sink.pieces.withLock { $0.append(d) } }
        #expect(graph.read { $0.voiceProcessing } == true)
        for _ in 0..<10 { graph.hear(tone(graph.micFormat!, seconds: 0.1)) }
        // One second at 48 kHz in: about one second at 24 kHz out (16-bit).
        let seconds = Double(sink.bytes / 2) / 24_000
        #expect(seconds > 0.9 && seconds <= 1.01, "\(seconds) s")
        let loud = PCM16.samples(sink.pieces.withLock { $0.last! }).map { abs(Int($0)) }.max() ?? 0
        #expect(loud > 10_000)
        engine.stop()
    }

    @Test func stopRemovesTheTapAndStopsTheEngine() throws {
        let graph = RecordingGraph()
        let engine = LiveAudioEngine(graph: { graph })
        let sink = Sink()
        try engine.start(inputRate: 16_000, outputRate: 24_000) { d in sink.pieces.withLock { $0.append(d) } }
        #expect(engine.microphoneOpen)
        #expect(graph.isRunning && graph.inputTapInstalled)
        engine.stop()
        #expect(!engine.microphoneOpen)
        #expect(!graph.isRunning)
        #expect(!graph.inputTapInstalled)
        // Nothing is delivered after stop, even if a buffer was in flight.
        let before = sink.count
        graph.hear(tone(graph.micFormat!, seconds: 0.1))
        #expect(sink.count == before)
        engine.stop()
        #expect(graph.read { $0.stops } == 1)
    }

    @Test func aSecondConversationGetsAFreshGraphAndNeverASecondTap() throws {
        let graphs = Mutex<[RecordingGraph]>([])
        let engine = LiveAudioEngine(graph: {
            let g = RecordingGraph()
            graphs.withLock { $0.append(g) }
            return g
        })
        for _ in 0..<3 {
            try engine.start(inputRate: 24_000, outputRate: 24_000) { _ in }
            try engine.start(inputRate: 24_000, outputRate: 24_000) { _ in }  // already on: nothing new
            engine.stop()
        }
        let all = graphs.withLock { $0 }
        #expect(all.count == 3)
        #expect(all.allSatisfy { $0.read { $0.doubleTaps } == 0 && !$0.isRunning && !$0.inputTapInstalled })
    }

    @Test func anEngineThatDoesNotStartLeavesNoTapBehind() throws {
        let graph = RecordingGraph(failStart: true)
        let engine = LiveAudioEngine(plainRetryDelay: 0, graph: { graph })
        #expect(throws: RecordingGraph.StartFailed.self) {
            try engine.start(inputRate: 24_000, outputRate: 24_000) { _ in }
        }
        #expect(!graph.inputTapInstalled)
        #expect(!graph.isRunning)
        #expect(!engine.microphoneOpen)
    }

    @Test func withoutEchoCancellationTheMicrophoneStillOpens() throws {
        let graph = RecordingGraph(failVoiceProcessing: true)
        let engine = LiveAudioEngine(plainRetryDelay: 0, graph: { graph })
        try engine.start(inputRate: 24_000, outputRate: 24_000) { _ in }
        #expect(engine.microphoneOpen)
        #expect(!engine.echoCancelled)
        #expect(graph.read { $0.voiceProcessing } == false)
        #expect(graph.isRunning)
        engine.stop()
    }

    @Test func theFirstChannelAloneIsTakenWhenAsked() throws {
        // Voice processing delivers several channels; the voice is the first.
        let layout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_Quadraphonic))
        let many = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: layout)
        let converter = try #require(PCMConverter(toCaptureFrom: many, sampleRate: 24_000, firstChannelOnly: true))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: many, frameCapacity: 4800))
        buffer.frameLength = 4800
        let channels = try #require(buffer.floatChannelData)
        for i in 0..<4800 {
            channels[0][i] = 0.5
            for c in 1..<4 { channels[c][i] = -0.5 }
        }
        let out = converter.samples(buffer)
        #expect(out.count > 2000)
        // Mixed with the others it would cancel out or go negative.
        #expect(out.dropFirst(200).allSatisfy { $0 > 12_000 })
    }

    @Test func whileMutedNothingTheMicrophoneHearsGoesOut() throws {
        let graph = RecordingGraph()
        let engine = LiveAudioEngine(graph: { graph })
        let sink = Sink()
        try engine.start(inputRate: 24_000, outputRate: 24_000) { d in sink.pieces.withLock { $0.append(d) } }
        engine.isMuted = true
        for _ in 0..<5 { graph.hear(tone(graph.micFormat!, seconds: 0.1)) }
        #expect(sink.bytes == 0)
        // The microphone stays open, so the voice still plays and unmuting is instant.
        #expect(graph.read { $0.running })
        engine.isMuted = false
        for _ in 0..<5 { graph.hear(tone(graph.micFormat!, seconds: 0.1)) }
        #expect(sink.bytes > 10_000)
        engine.stop()
    }

    @Test func withEchoCancellationItSaysSo() throws {
        let graph = RecordingGraph()
        let engine = LiveAudioEngine(graph: { graph })
        try engine.start(inputRate: 24_000, outputRate: 24_000) { _ in }
        #expect(engine.echoCancelled)
        engine.stop()
        #expect(!engine.echoCancelled)
    }

    @Test func interruptDropsEverythingQueuedAndLaterVoiceStillPlays() throws {
        let graph = RecordingGraph()
        let engine = LiveAudioEngine(graph: { graph })
        try engine.start(inputRate: 24_000, outputRate: 24_000) { _ in }
        for _ in 0..<5 { engine.play(voice(seconds: 0.1, rate: 24_000)) }
        #expect(engine.queuedPieces == 5)
        #expect(graph.read { $0.scheduled.map(\.frames) } == Array(repeating: 2_400, count: 5))
        graph.playOne()
        #expect(engine.queuedPieces == 4)
        engine.interrupt()
        #expect(graph.read { $0.flushes } == 1)
        #expect(engine.queuedPieces == 0)
        #expect(graph.read { $0.scheduled.isEmpty })
        engine.play(voice(seconds: 0.1, rate: 24_000))
        #expect(engine.queuedPieces == 1)
        engine.stop()
    }

    @Test func voiceIsNotPlayedOnceStopped() throws {
        let graph = RecordingGraph()
        let engine = LiveAudioEngine(graph: { graph })
        try engine.start(inputRate: 24_000, outputRate: 24_000) { _ in }
        engine.stop()
        engine.play(voice(seconds: 0.1, rate: 24_000))
        #expect(graph.read { $0.scheduled.isEmpty })
    }

    @Test func pcm16RoundTrips() {
        let samples: [Int16] = [0, 1, -1, .max, .min, 12_345]
        #expect(PCM16.samples(PCM16.data(samples)) == samples)
        #expect(PCM16.data([0x0102]) == Data([0x02, 0x01]))
    }
}

/// The real `AVAudioEngine` voice path, rendered offline (manual rendering:
/// no device opens, nothing is heard): the model's voice is audible until
/// `interrupt()` and silent from the very next rendered frame.
final class OfflineGraph: LiveAudioGraph, @unchecked Sendable {
    let engine = AVAudioEngine()
    let voice = LiveVoicePlayer()
    let format: AVAudioFormat

    init(rate: Double) {
        format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
    }

    func prepare(playerFormat: AVAudioFormat, voiceProcessing: Bool) throws -> AVAudioFormat? {
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_800)
        engine.attach(voice.node)
        engine.connect(voice.node, to: engine.mainMixerNode, format: playerFormat)
        return nil  // no microphone
    }

    func installInputTap(format: AVAudioFormat, _ block: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {}
    func removeInputTap() {}
    var inputTapInstalled: Bool { false }

    func start() throws {
        try engine.start()
        voice.start()
    }

    func stop() {
        voice.stop()
        engine.stop()
    }

    var isRunning: Bool { engine.isRunning }

    // The app's own player, as `DeviceAudioGraph` uses it.
    func schedule(_ buffer: AVAudioPCMBuffer, done: @escaping @Sendable () -> Void) { voice.schedule(buffer, done: done) }
    func flushPlayer() { voice.flush() }

    /// Renders `frames` and returns the peak of each 1 ms slice.
    func render(_ frames: Int) throws -> [Float] {
        let out = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: AVAudioFrameCount(frames))!
        let status = try engine.renderOffline(AVAudioFrameCount(frames), to: out)
        #expect(status == .success)
        let slice = Int(format.sampleRate / 1000)
        let data = out.floatChannelData![0]
        return stride(from: 0, to: Int(out.frameLength), by: slice).map { start in
            (start..<min(start + slice, Int(out.frameLength))).reduce(Float(0)) { max($0, abs(data[$1])) }
        }
    }
}

@Suite struct LiveAudioOfflineTests {
    @Test func theModelsVoiceFallsSilentOnTheFirstFrameAfterInterrupt() throws {
        let rate = 24_000.0
        let graph = OfflineGraph(rate: rate)
        let engine = LiveAudioEngine(voiceProcessing: false, graph: { graph })
        try engine.start(inputRate: 24_000, outputRate: 24_000) { _ in }
        #expect(!engine.microphoneOpen || !graph.inputTapInstalled)
        for _ in 0..<10 { engine.play(voice(seconds: 0.1, rate: rate)) }  // one second queued
        let before = try graph.render(Int(rate * 0.1))
        #expect(before.dropFirst(5).allSatisfy { $0 > 0.1 }, "the voice plays before the cut")
        engine.interrupt()
        let after = try graph.render(Int(rate * 0.1))
        let audibleMs = after.prefix { $0 > 0.001 }.count
        print("MEASURED live barge-in on AVAudioEngine (offline render): \(audibleMs) ms of voice after interrupt(), \(after.filter { $0 > 0.001 }.count) audible ms in the next 100 ms")
        #expect(audibleMs == 0)
        #expect(after.allSatisfy { $0 <= 0.001 })
        // The next reply plays.
        engine.play(voice(seconds: 0.1, rate: rate))
        let next = try graph.render(Int(rate * 0.2))
        #expect(next.dropFirst(5).contains { $0 > 0.1 })
        engine.stop()
        #expect(!graph.isRunning)
    }
}

/// The real microphone and speaker. Live only (ZY_LIVE_TESTS=1) and only
/// when this process already has microphone access: the permission prompt
/// is left to the user. Opens the default microphone for half a second
/// (the orange indicator shows meanwhile), plays nothing, keeps nothing.
@Suite(.serialized) struct LiveAudioEndToEndTests {
    static func ready(_ test: String) -> Bool {
        guard LiveTests.ready(test) else { return false }
        guard MicrophoneCapture().authorization == .authorized else {
            printSkipped(test, reason: "this process has no microphone access (the prompt is left to the user)")
            return false
        }
        return true
    }

    /// Whether any process has the default input device running.
    static func inputRunningSomewhere() -> Bool? {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr
        else { return nil }
        var running = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr else { return nil }
        return running != 0
    }

    @Test(.enabled(if: ready("LiveAudioEndToEndTests.endingReleasesTheRealMicrophone")))
    func endingReleasesTheRealMicrophone() async throws {
        let graph = Mutex<DeviceAudioGraph?>(nil)
        let engine = LiveAudioEngine(graph: {
            let g = DeviceAudioGraph()
            graph.withLock { $0 = g }
            return g
        })
        let bytes = Mutex(0)
        try engine.start(inputRate: 24_000, outputRate: 24_000) { d in bytes.withLock { $0 += d.count } }
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(engine.microphoneOpen)
        #expect(Self.inputRunningSomewhere() == true)
        engine.stop()
        let g = try #require(graph.withLock { $0 })
        #expect(!g.engine.isRunning)
        #expect(!g.inputTapInstalled)
        #expect(!engine.microphoneOpen)
        let seconds = Double(bytes.withLock { $0 } / 2) / 24_000
        #expect(seconds > 0.2, "only \(seconds) s of audio")
        try await Task.sleep(nanoseconds: 300_000_000)
        // Another app may hold the microphone too; then this says nothing about us.
        print("MEASURED default input running somewhere after stop: \(String(describing: Self.inputRunningSomewhere()))")
    }
}
