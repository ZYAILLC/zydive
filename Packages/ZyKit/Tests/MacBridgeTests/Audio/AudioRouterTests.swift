import Foundation
import Synchronization
import Testing

@testable import MacBridge

/// The pre-roll: audio from key down is held until the recognizer is ready
/// and then fed first, in order.
@Suite struct AudioRouterTests {
    @Test func audioBeforeTheRecognizerIsReadyIsFedFirstInOrder() {
        let router = AudioRouter()
        let session = ScriptedSession(behavior: .hang, log: CallLog())
        // 0.4 s of speech before the model is loaded: more than a first word.
        router.receive(contentsOf: Tone.numbered(20))
        #expect(router.heldChunks == 20)
        #expect(abs(router.heldSeconds - 0.4) < 1e-9)
        #expect(session.fed.isEmpty)

        router.attach(session)
        #expect(router.heldChunks == 0)
        router.receive(contentsOf: Tone.numbered(5, from: 20))
        #expect(session.fed.compactMap(Tone.index) == Array(0..<25))
    }

    @Test func atLeastTheMinimumPreRollIsKeptEvenWithTheSmallestCapacity() {
        let router = AudioRouter(capacity: AudioRouter.minimumPreRoll)
        router.receive(contentsOf: Tone.numbered(30))  // 0.6 s, twice the capacity
        let session = ScriptedSession(behavior: .hang, log: CallLog())
        router.attach(session)
        let indices = session.fed.compactMap(Tone.index)
        // The start is kept, the overflow at the end is dropped.
        #expect(indices == Array(0..<15))
        #expect(Double(indices.count) * 0.02 >= AudioRouter.minimumPreRoll - 1e-9)
    }

    @Test func releasingBeforeTheRecognizerIsReadyStillFeedsEverythingAndEndsTheInput() {
        let router = AudioRouter()
        router.receive(contentsOf: Tone.numbered(10))
        router.close()
        router.receive(contentsOf: Tone.numbered(3, from: 10))  // after close: ignored
        let session = ScriptedSession(behavior: .hang, log: CallLog())
        router.attach(session)
        #expect(session.fed.compactMap(Tone.index) == Array(0..<10))
        #expect(session.finished)
    }

    @Test func closingAfterAttachEndsTheInputOnce() {
        let router = AudioRouter()
        let log = CallLog()
        let session = ScriptedSession(behavior: .hang, log: log)
        router.attach(session)
        router.close()
        router.close()
        #expect(session.finished)
        #expect(log.all.filter { $0 == "session.finishInput" }.count == 1)
    }

    @Test func discardDropsHeldAudioAndFeedsNothingMore() {
        let router = AudioRouter()
        router.receive(contentsOf: Tone.numbered(10))
        router.discard()
        #expect(router.heldChunks == 0)
        #expect(router.heldSeconds == 0)
        let session = ScriptedSession(behavior: .hang, log: CallLog())
        router.attach(session)
        router.receive(contentsOf: Tone.numbered(2))
        #expect(session.fed.isEmpty)
        #expect(!session.finished)
    }

    @Test func statsSeparateSpeechFromSilence() {
        let router = AudioRouter(silenceLevel: 0.2)
        router.receive(contentsOf: Tone.silence(seconds: 0.5))
        router.receive(contentsOf: Tone.silence(seconds: 0.5, amplitude: 0.001))  // about -60 dBFS
        var stats = router.stats
        #expect(abs(stats.seconds - 1.0) < 1e-6)
        #expect(stats.loudSeconds == 0)
        router.receive(contentsOf: Tone.chunks(seconds: 0.2))
        stats = router.stats
        #expect(abs(stats.loudSeconds - 0.2) < 1e-6)
        #expect(stats.peakLevel > 0.7)
    }

    @Test func levelIsReportedAtMostOncePerInterval() {
        let levels = Mutex<[Double]>([])
        let router = AudioRouter(levelInterval: 0.1, onLevel: { l in levels.withLock { $0.append(l) } })
        router.receive(contentsOf: Tone.chunks(seconds: 1.0, chunk: 0.02))
        let count = levels.withLock { $0.count }
        #expect(count >= 9 && count <= 11)
        #expect(levels.withLock { $0.allSatisfy { $0 > 0.5 } })
    }
}

extension AudioRouter {
    func receive(contentsOf chunks: [AudioChunk]) {
        for chunk in chunks { receive(chunk) }
    }
}
