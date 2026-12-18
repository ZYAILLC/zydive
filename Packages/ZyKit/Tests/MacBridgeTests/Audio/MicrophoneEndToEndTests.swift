import Foundation
import Synchronization
import Testing
import TestSupport

@testable import MacBridge

/// The real microphone. Live only (ZY_LIVE_TESTS=1) and only when this
/// process already has microphone access: the test never shows the
/// permission prompt. Audio stays in memory and is dropped at the end.
@Suite(.serialized) struct MicrophoneEndToEndTests {
    static func ready(_ test: String) -> Bool {
        guard LiveTests.ready(test) else { return false }
        guard MicrophoneCapture().authorization == .authorized else {
            printSkipped(test, reason: "this process has no microphone access (the prompt is left to the user)")
            return false
        }
        return true
    }

    @Test(.enabled(if: ready("MicrophoneEndToEndTests.theMicrophoneDeliversCaptureFormatAudioUntilStopped")))
    func theMicrophoneDeliversCaptureFormatAudioUntilStopped() async throws {
        let mic = MicrophoneCapture()
        let received = Mutex<[AudioChunk]>([])
        try mic.start { chunk in received.withLock { $0.append(chunk) } }
        try await Task.sleep(nanoseconds: 600_000_000)
        mic.stop()
        let chunks = received.withLock { $0 }
        let seconds = chunks.reduce(0) { $0 + $1.duration }
        #expect(seconds > 0.3, "only \(seconds) s of audio in 0.6 s")
        #expect(chunks.allSatisfy { $0.sampleRate == AudioChunk.captureSampleRate })
        // Nothing arrives after stop().
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(received.withLock { $0.count } == chunks.count)
        // A second start works (the tap was removed).
        try mic.start { _ in }
        mic.stop()
    }
}
