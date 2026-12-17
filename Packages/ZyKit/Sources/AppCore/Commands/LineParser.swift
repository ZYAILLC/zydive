// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Turns streamed model text into commands as soon as each line is complete.
///
/// Feed text in any chunks; each finished line (ended by a line feed) comes
/// back immediately as a command or a rejection. Code fences are skipped,
/// prose is kept for debugging. With `norm1000` the lines are read on the
/// 0-1000 grid and returned in frame pixels.
public struct LineParser: Sendable {
    public enum Grammar: Sendable {
        /// `ask` and `plan`, then Freefall's grammar (`CommandParser.parse`).
        case full
        /// Freefall's grammar only (`CommandParser.parseCompatible`).
        case compatible
    }

    public enum SetupError: Error, Equatable {
        /// `norm1000` needs the frame size to convert to pixels.
        case gridNeedsFrameSize
    }

    public let width: Int?
    public let height: Int?
    public let space: CoordinateSpace
    public let elements: ElementTable?
    public let grammar: Grammar
    /// Lines that were neither commands nor rejections.
    public private(set) var prose: [String] = []
    /// Commands and rejections so far; the next line's index.
    public private(set) var count = 0
    private var buffer: Scalars = []
    private var inFence = false

    public init(
        width: Int?, height: Int?, space: CoordinateSpace = .pixels, elements: ElementTable? = nil,
        grammar: Grammar = .full
    ) throws(SetupError) {
        if space == .norm1000 {
            guard let width, let height, width > 0, height > 0 else { throw .gridNeedsFrameSize }
        }
        self.width = width
        self.height = height
        self.space = space
        self.elements = elements
        self.grammar = grammar
    }

    /// Text not yet ended by a line feed.
    public var pending: String { buffer.string }

    public mutating func feed(_ chunk: String) -> [LineResult] {
        buffer += chunk.unicodeScalars
        var out: [LineResult] = []
        while let nl = buffer.firstIndex(of: "\n") {
            let line = Array(buffer[..<nl])
            buffer.removeSubrange(...nl)
            if let r = handle(line) { out.append(r) }
        }
        return out
    }

    /// The last line, when the reply ended without a line feed.
    public mutating func flush() -> [LineResult] {
        let line = buffer
        buffer = []
        if Py.strip(line).isEmpty { return [] }
        return handle(line).map { [$0] } ?? []
    }

    private mutating func handle(_ rawLine: Scalars) -> LineResult? {
        var line = rawLine
        let stripped = Py.strip(rawLine)
        if stripped.count >= 3, stripped[0] == "`", stripped[1] == "`", stripped[2] == "`" {
            inFence.toggle()
            let rest = Py.strip(stripped.drop { $0 == "`" })
            // ```text is a language tag; ```click 1 2``` is a command.
            let isTag =
                !rest.isEmpty
                && rest.allSatisfy { Py.isASCIIAlpha($0) || Py.isASCIIDigit($0) || $0 == "_" || $0 == "-" }
            if rest.isEmpty || (isTag && !LineGrammar.isVerb(Py.lower(rest))) { return nil }
            line = rest
        }
        let parsed: Parsed?
        switch space {
        case .pixels:
            parsed = parse(line, Bounds(width: width, height: height))
        case .norm1000:
            parsed = parse(line, Bounds(width: Grid.size + 1, height: Grid.size + 1))
                .map { Grid.toFrame($0, width: width!, height: height!) }
        }
        guard let parsed else {
            if !stripped.isEmpty { prose.append(stripped.string) }
            return nil
        }
        defer { count += 1 }
        return parsed.result(index: count)
    }

    private func parse(_ line: Scalars, _ bounds: Bounds) -> Parsed? {
        switch grammar {
        case .full: CommandParser.parseFull(line, bounds: bounds, elements: elements)
        case .compatible: LineGrammar.parse(line, bounds: bounds, elements: elements)
        }
    }
}
