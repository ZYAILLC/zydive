// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Reads one streamed reply: every piece goes through a `StreamGuard` (so a
/// piece delivered twice, out of order or after a reconnect runs once), then
/// through the line parser. Reading stops at `done` or after `maxLines`
/// valid lines; anything after that is never returned.
struct ReplyReader: Sendable {
    private var parser: LineParser
    private var guardian = StreamGuard()
    let maxLines: Int
    /// Valid command lines returned so far.
    private(set) var valid = 0
    /// `done` was read or the line limit reached.
    private(set) var cut = false
    /// Some text arrived.
    private(set) var sawText = false

    init(width: Int, height: Int, space: CoordinateSpace, table: ElementTable?, maxLines: Int) throws {
        parser = try LineParser(width: width, height: height, space: space, elements: table)
        self.maxLines = maxLines
    }

    /// Why the stream can no longer be trusted, or nil.
    var diverged: String? { guardian.diverged }
    /// Pieces still waiting for a gap that never filled.
    var missing: Int { guardian.missing }

    mutating func plain(_ chunk: String) -> [LineResult] { take(guardian.feed(chunk)) }

    mutating func delta(_ delta: StreamDelta) -> [LineResult] { take(guardian.feed(delta)) }

    /// The last line, when the reply ended without a line feed.
    mutating func finish() -> [LineResult] {
        cut ? [] : limit(parser.flush())
    }

    private mutating func take(_ text: String) -> [LineResult] {
        guard !text.isEmpty else { return [] }
        sawText = true
        guard !cut else { return [] }
        return limit(parser.feed(text))
    }

    private mutating func limit(_ results: [LineResult]) -> [LineResult] {
        var out: [LineResult] = []
        for result in results {
            if cut { break }
            out.append(result)
            guard case .command(let line) = result else { continue }
            valid += 1
            if case .done = line.command { cut = true }
            if valid >= maxLines { cut = true }
        }
        return out
    }
}
