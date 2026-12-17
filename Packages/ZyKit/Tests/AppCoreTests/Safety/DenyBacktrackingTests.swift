// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing
import TestSupport

@testable import AppCore

/// The deny check stays linear on adversarial input: every prefix of
/// `fixtures/backtracking.json` with every unit repeated, and up to the
/// 2,000-character `type` cap. A check must not grow faster than linear,
/// must never run out of time (which denies where Python may allow), and
/// must be quick at the cap.
@Suite struct DenyBacktrackingTests {
    struct Data: Sendable {
        let prefixes: [String]
        let units: [String]
        let sizes: [Int]
        let cap: Int
    }

    static let data: Data = {
        let raw = try! Fixtures.data("backtracking.json", in: Bundle.module)
        let o = try! JSONSerialization.jsonObject(with: raw) as! [String: Any]
        return Data(
            prefixes: o["prefixes"] as! [String], units: o["units"] as! [String], sizes: o["sizes"] as! [Int],
            cap: o["cap"] as! Int)
    }()

    /// Below this a timing is mostly noise, so growth is not judged on it.
    static let floorMS = 1.0
    /// Linear growth doubles the time when the input doubles; quadratic is 4x.
    static let maxRatio = 3.0
    /// Four times the input: linear is 4x, quadratic 16x.
    static let maxQuarterRatio = 8.0
    /// The slowest search at the cap takes a few ms (Freefall allows 15 ms).
    static let capMS = 25.0
    /// A check this slow at a small size is exponential.
    static let abortMS = 500.0

    /// CPU time of this thread, so other tests running in parallel do not
    /// count.
    static func cpuMS(_ body: () -> Void) -> Double {
        let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        body()
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start) / 1e6
    }

    /// Best of `runs` timings of `check`.
    static func ms(_ runs: Int, _ check: () -> Void) -> Double {
        (0..<runs).map { _ in cpuMS(check) }.min()!
    }

    /// The two timings when the bigger input grows faster than linear on
    /// every try. Each try times the two back to back, several times, and
    /// judges the smallest ratio: a busy machine moves threads between fast
    /// and slow cores, and a pair timed together runs on one of them.
    static func grows(_ ratio: Double, _ small: () -> Void, _ big: () -> Void) -> (Double, Double)? {
        var last: (Double, Double)?
        for runs in [1, 5, 15] {
            var pairs: [(Double, Double)] = []
            for _ in 0..<runs { pairs.append((cpuMS(small), cpuMS(big))) }
            let bigBest = pairs.map(\.1).min()!
            let best = pairs.min { $0.1 / max($0.0, floorMS / 2) < $1.1 / max($1.0, floorMS / 2) }!
            if !(bigBest > floorMS && best.1 > ratio * max(best.0, floorMS / 2)) { return nil }
            last = best
        }
        return last
    }

    /// The prefix and as many whole units as fit in `length` characters.
    static func whole(_ prefix: String, _ unit: String, _ length: Int) -> String {
        let n = max((length - prefix.unicodeScalars.count) / unit.unicodeScalars.count, 1)
        return prefix + String(repeating: unit, count: n)
    }

    @Test func theFixtureIsComplete() {
        #expect(Self.data.prefixes.count == 10)
        #expect(Self.data.units.count > 150)
        #expect(Self.data.sizes == [10, 20, 40, 80])
        #expect(Self.data.cap == 2000)
    }

    /// One prefix per test, so the prefixes run in parallel. Each text is
    /// normalized first (no pattern there; see the next test), then the
    /// deny patterns search it.
    @Test(arguments: 0..<10)
    func everySearchStaysLinear(_ index: Int) {
        let d = Self.data
        let prefix = d.prefixes[index]
        var slow: [String] = []
        var worst = (0.0, "")
        for unit in d.units {
            let label = "\(Show.text(prefix)) + \(Show.text(unit))"
            let text = { (n: Int) in ShellText.normalizeForDeny((prefix + String(repeating: unit, count: n)).scalars) }
            if let n = d.sizes.first(where: { n in
                let t = text(n)
                return Self.ms(1) { _ = ShellText.denies(t) } > Self.abortMS
            }) {
                slow.append("\(label) x \(n): over \(Self.abortMS) ms")
                continue
            }
            let texts = [
                text(d.sizes[d.sizes.count - 2]), text(d.sizes[d.sizes.count - 1]),
                ShellText.normalizeForDeny(Self.whole(prefix, unit, d.cap / 4).scalars),
                ShellText.normalizeForDeny(Self.whole(prefix, unit, d.cap).scalars),
            ]
            var pairs = [(0, 1, Self.maxRatio, "x 40 to x 80")]
            // Only texts with the same answer compare: a match ends early.
            if ShellText.denies(texts[2]) == ShellText.denies(texts[3]) {
                pairs.append((2, 3, Self.maxQuarterRatio, "quarter cap to cap"))
            }
            for (a, b, ratio, what) in pairs {
                if let (s, t) = Self.grows(ratio, { _ = ShellText.denies(texts[a]) }, { _ = ShellText.denies(texts[b]) }) {
                    slow.append("\(label): \(what) \(String(format: "%.2f -> %.2f", s, t)) ms")
                }
            }
            let atCap = Self.ms(3) { _ = ShellText.denies(texts[3]) }
            if atCap > worst.0 { worst = (atCap, label) }
            if atCap > Self.capMS, Self.ms(9, { _ = ShellText.denies(texts[3]) }) > Self.capMS {
                slow.append("\(label): \(String(format: "%.1f", atCap)) ms at the cap")
            }
            // Never out of time: every search that runs finishes with Python's kind of answer.
            let words = ShellText.wordsIn(texts[3])
            #expect(
                ShellText.denyChecks.allSatisfy { $0.needs & words == 0 || $0.regex.search(texts[3]) != .timedOut },
                "\(label) timed out")
        }
        print("slowest search at the cap after \(Show.text(prefix)): \(String(format: "%.2f", worst.0)) ms, \(worst.1)")
        #expect(slow.isEmpty, "\(slow.joined(separator: "\n"))")
    }

    /// The normalization reads every character a fixed number of times:
    /// every unit, after the prefixes that open a quote, a `$'...'` or a
    /// here-document.
    @Test(arguments: ["", "echo $'", "cat <<E\n"])
    func normalizationStaysLinear(_ prefix: String) {
        var slow: [String] = []
        for unit in Self.data.units {
            let quarter = Self.whole(prefix, unit, Self.data.cap / 4).scalars
            let cap = Self.whole(prefix, unit, Self.data.cap).scalars
            if let (s, t) = Self.grows(
                Self.maxQuarterRatio, { _ = ShellText.normalizeForDeny(quarter) }, { _ = ShellText.normalizeForDeny(cap) })
            {
                slow.append("\(Show.text(prefix)) + \(Show.text(unit)): \(String(format: "%.2f -> %.2f", s, t)) ms")
            }
        }
        #expect(slow.isEmpty, "\(slow.joined(separator: "\n"))")
    }

    /// A search that runs out of time denies: the rules fail closed.
    @Test func aSearchThatRunsOutOfTimeDenies() {
        let re = PyRegex(#"(a+)+b"#)
        let text = String(repeating: "a", count: 40).scalars
        let clock = ContinuousClock()
        let start = clock.now
        #expect(re.search(text) == .timedOut)
        #expect(ShellText.denies(re.search(text)))
        #expect(clock.now - start < .seconds(5))
    }
}
