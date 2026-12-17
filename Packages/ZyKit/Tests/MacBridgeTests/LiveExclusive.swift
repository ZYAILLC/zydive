import Testing

/// Live suites put windows on screen, move the real pointer, bring apps to
/// the front and capture the screen. Two of them at once fight over all of
/// that, so every live suite takes one process-wide lock for its whole run:
/// live suites run one after another even when Swift Testing runs suites in
/// parallel. Suites without this trait are not held up.
///
/// Use it next to `.serialized`, which keeps the tests inside a suite in
/// order: `@Suite(.serialized, .liveExclusive)`.
struct LiveExclusive: SuiteTrait, TestScoping {
    var isRecursive: Bool { false }

    /// Only the suite itself takes the lock, once for all its tests.
    func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        test.isSuite ? self : nil
    }

    func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
    ) async throws {
        await LiveGate.shared.enter()
        do {
            try await function()
        } catch {
            await LiveGate.shared.leave()
            throw error
        }
        await LiveGate.shared.leave()
    }
}

extension Trait where Self == LiveExclusive {
    /// Runs this live suite while no other live suite runs.
    static var liveExclusive: Self { Self() }
}

/// One live suite at a time, first come first served.
actor LiveGate {
    static let shared = LiveGate()

    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func enter() async {
        guard busy else {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func leave() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }
}
