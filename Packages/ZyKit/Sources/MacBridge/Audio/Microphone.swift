// Portions derived from Freefall (MIT). See NOTICE.
import AVFoundation
import AudioToolbox
import Foundation

/// Microphone permission, as the system reports it.
public enum MicAuthorization: Sendable, Equatable {
    case notDetermined
    case denied
    case authorized

    init(_ status: AVAuthorizationStatus) {
        switch status {
        case .authorized: self = .authorized
        case .notDetermined: self = .notDetermined
        default: self = .denied
        }
    }
}

public enum MicrophoneError: Error, Equatable, Sendable {
    /// The input device reports a format that cannot be converted.
    case unsupportedFormat
}

/// Where push-to-talk gets its audio. `MicrophoneCapture` is the real one;
/// tests use sources that play synthesized speech or silence.
public protocol MicrophoneSource: Sendable {
    var authorization: MicAuthorization { get }

    /// Shows the system permission prompt when the status is not determined.
    /// Only the app calls this, on the first hold of the talk key.
    func requestAccess() async -> Bool

    /// Opens the microphone. `onAudio` receives capture-format chunks
    /// (`AudioChunk.captureSampleRate`, mono Int16), in order, on any thread,
    /// until `stop()`.
    func start(_ onAudio: @escaping @Sendable (AudioChunk) -> Void) throws

    /// Closes the microphone. When it returns, no more chunks are delivered.
    func stop()
}

/// The real microphone: `AVAudioEngine`'s input node, converted to the
/// capture format. Nothing starts it until the user holds the talk key, and
/// it stops on release, Esc or the time limit.
public final class MicrophoneCapture: MicrophoneSource, @unchecked Sendable {
    /// Core Audio device to open; nil = the system default input.
    public let deviceID: UInt32?
    /// The microphone chosen in Settings, by UID, read at every start.
    private let selection: (@Sendable () -> String?)?
    private let devices: @Sendable () -> [InputDevice]
    private let lock = NSLock()
    // Guarded by `lock`.
    private var engine: AVAudioEngine?
    private var tap: TapProcessor?

    public init(deviceID: UInt32? = nil) {
        self.deviceID = deviceID
        selection = nil
        devices = { [] }
    }

    /// Opens the microphone `selection` names (a Core Audio UID) at each
    /// start; the system default when it names none, or one that is gone.
    public init(selection: @escaping @Sendable () -> String?, devices: @escaping @Sendable () -> [InputDevice] = InputDevices.list) {
        deviceID = nil
        self.selection = selection
        self.devices = devices
    }

    /// The device the next start opens; nil for the system default.
    public var selectedDeviceID: UInt32? {
        guard let selection else { return deviceID }
        return InputDevices.deviceID(for: selection(), in: devices())
    }

    public var authorization: MicAuthorization {
        MicAuthorization(AVCaptureDevice.authorizationStatus(for: .audio))
    }

    public func requestAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public func start(_ onAudio: @escaping @Sendable (AudioChunk) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        guard engine == nil else { return }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if var id = selectedDeviceID, let unit = input.audioUnit {
            // A device that vanished since Settings listed it: keep the default.
            _ = AudioUnitSetProperty(
                unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                &id, UInt32(MemoryLayout<UInt32>.size))
        }
        let format = MicTap.tapFormat(hardware: input.inputFormat(forBus: 0), node: input.outputFormat(forBus: 0))
        guard let converter = PCMConverter(toCaptureFrom: format) else { throw MicrophoneError.unsupportedFormat }
        let tap = TapProcessor(converter: converter, onAudio: onAudio)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in tap.handle(buffer) }
        do {
            try engine.start()
        } catch {
            // Left in place, this tap makes the next start install a second
            // one on bus 0, and AVAudioEngine raises an uncaught exception.
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
        self.tap = tap
    }

    public func stop() {
        lock.lock()
        let engine = self.engine
        let tap = self.tap
        self.engine = nil
        self.tap = nil
        lock.unlock()
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        tap?.close()
    }
}

/// Converts tap buffers and passes them on. The tap block runs on Core
/// Audio's thread; `close()` waits for a call in progress, so nothing is
/// delivered after `MicrophoneCapture.stop()` returns.
final class TapProcessor: @unchecked Sendable {
    private let lock = NSLock()
    // Guarded by `lock`.
    private let converter: PCMConverter
    private let onAudio: @Sendable (AudioChunk) -> Void
    private var closed = false

    init(converter: PCMConverter, onAudio: @escaping @Sendable (AudioChunk) -> Void) {
        self.converter = converter
        self.onAudio = onAudio
    }

    func handle(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !closed else { return }
        let samples = converter.samples(buffer)
        guard !samples.isEmpty else { return }
        onAudio(AudioChunk(samples: samples, sampleRate: converter.output.sampleRate))
    }

    func close() {
        lock.lock()
        closed = true
        lock.unlock()
    }
}
