import AppCore
import Foundation
import Synchronization
import TestSupport
import Testing

@testable import Bench

/// The parts of the real live-conversation bench that run without a model:
/// the stand-in microphone and the checks of each conversation.
@Suite struct RealtimeConversationTests {
    @Test func theMicrophoneSpeaksAtSpeakingPaceThenGoesQuiet() async throws {
        let mic = SpeakingMicrophone()
        let pieces = Mutex<[Data]>([])
        try mic.start(inputRate: 24_000, outputRate: 24_000) { d in pieces.withLock { $0.append(d) } }
        #expect(mic.microphoneOpen)
        let started = Date()
        // 0.3 s of speech at 24 kHz.
        let ended = await mic.speak([Int16](repeating: 1000, count: 7_200), rate: 24_000)
        #expect(ended.timeIntervalSince(started) >= 0.25, "speech goes out at speaking pace, not at once")
        try await Task.sleep(for: .milliseconds(250))
        mic.stop()
        #expect(!mic.microphoneOpen)
        let all = pieces.withLock { $0 }
        #expect(all.allSatisfy { $0.count == 4_800 }, "0.1 s pieces of 16-bit samples")
        let loud = all.filter { d in d.withUnsafeBytes { $0.bindMemory(to: Int16.self).contains { $0 != 0 } } }
        #expect(loud.count == 3)
        #expect(all.count > loud.count, "silence follows, as a microphone gives")
    }

    @Test func stoppingReleasesAWaitingSentence() async throws {
        let mic = SpeakingMicrophone()
        try mic.start(inputRate: 24_000, outputRate: 24_000) { _ in }
        async let ended = mic.speak([Int16](repeating: 1, count: 240_000), rate: 24_000)
        try await Task.sleep(for: .milliseconds(150))
        mic.stop()
        _ = await ended
        #expect(!mic.microphoneOpen)
    }

    static func entry(_ kind: String, _ fields: [String: String]) -> FixtureLogEntry {
        var object: [String: Any] = ["seq": 1, "time": 0.0, "kind": kind]
        for (k, v) in fields { object[k] = v }
        let line = String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        return FixtureLogEntry(line: Substring(line))!
    }

    @Test(arguments: TaskLanguage.allCases)
    func eachConversationHasItsOwnCheck(_ l: TaskLanguage) {
        let all = RealtimeScenarios.all(l)
        #expect(all.map(\.name) == ["search-then-second", "form-then-other-city", "message-with-a-question"])
        let search = all[0]
        #expect(search.check([Self.entry("search.opened", ["title": AcceptanceTask.secondResult])], [:], []).isEmpty)
        #expect(!search.check([Self.entry("search.opened", ["title": "Jev Alpha"])], [:], []).isEmpty)

        let form = all[1]
        let city = l == .en ? "Porto" : "苏州"
        #expect(form.check([], ["form-name": AcceptanceTask.name(l), "form-city": city], []).isEmpty)
        #expect(!form.check([Self.entry("form.submitted", [:])], ["form-name": AcceptanceTask.name(l), "form-city": city], []).isEmpty)
        #expect(!form.check([], ["form-name": AcceptanceTask.name(l), "form-city": AcceptanceTask.city(l)], []).isEmpty)

        let message = all[2]
        let sent = Self.entry("chat.sent", ["id": AcceptanceTask.designContact, "text": AcceptanceTask.message(l) + "."])
        #expect(message.check([sent], [:], [l == .en ? "There are two." : "有两个。"]).isEmpty)
        #expect(message.check([sent], [:], ["Done."]) == ["the question was not answered"])
        #expect(!message.check([sent, sent], [:], ["two"]).isEmpty)
        #expect(message.allows == [.send])
        if l == .zh {
            // Digits and the spaces around them say the same.
            let spaced = Self.entry("chat.sent", ["id": AcceptanceTask.designContact, "text": "周四 3 点可以"])
            #expect(message.check([spaced], [:], ["有两个。"]).isEmpty)
            let other = Self.entry("chat.sent", ["id": AcceptanceTask.designContact, "text": "周五 3 点可以"])
            #expect(!message.check([other], [:], ["有两个。"]).isEmpty)
        }
    }

    @Test func theLiveOptionNamesTheRealtimeModel() throws {
        #expect(try BenchOptions.parse(["--live", "gpt-realtime-2.1"]).live == "gpt-realtime-2.1")
        #expect(try BenchOptions.parse([]).live == nil)
    }
}
