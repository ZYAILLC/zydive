// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Parses one command line.
///
/// Two layers:
/// - `parseCompatible` reads the line grammar exactly as Freefall's Python
///   parser does (the parity data checks every case).
/// - `parse` first recognizes ZyDive's own `ask` and `plan` lines, then
///   hands everything else to `parseCompatible`.
///
/// Lenient: bullets, numbering, backticks, code fences (in `LineParser`),
/// `click(10, 20)`, smart quotes and commas are accepted. Lines that do not
/// start with a command word, and capitalised sentences such as "Type the
/// query", are prose and return nil. A quote that never closes, a point
/// outside the screenshot, or `#N` without an element table is rejected.
public enum CommandParser {
    /// Freefall's grammar. `width`/`height`: the screenshot the model saw
    /// (nil: any non-negative point). `elements`: this round's element table.
    public static func parseCompatible(
        _ line: String, width: Int?, height: Int?, index: Int = 0, elements: ElementTable? = nil
    ) -> LineResult? {
        LineGrammar.parse(line.scalars, bounds: Bounds(width: width, height: height), elements: elements)?
            .result(index: index)
    }

    /// The full grammar: `ask`, `plan`, then everything `parseCompatible` reads.
    public static func parse(
        _ line: String, width: Int?, height: Int?, index: Int = 0, elements: ElementTable? = nil
    ) -> LineResult? {
        parseFull(line.scalars, bounds: Bounds(width: width, height: height), elements: elements)?
            .result(index: index)
    }

    static func parseFull(_ line: Scalars, bounds: Bounds, elements: ElementTable?) -> Parsed? {
        if let own = AskPlanGrammar.parse(line) { return own }
        guard let p = LineGrammar.parse(line, bounds: bounds, elements: elements) else { return nil }
        if case .rejected(let raw, let reason) = p, reason.hasSuffix(freefallSecretRefusal) {
            // The parity text names Freefall; our feedback names this app.
            let head = reason.dropLast(freefallSecretRefusal.count)
            return .rejected(raw: raw, reason: head + "\(Brand.appName) never asks for one on screen")
        }
        return p
    }

    private static let freefallSecretRefusal = "Freefall never asks for one on screen"

    /// Text that asks the user for a password, PIN or one-time code (never
    /// drawn, shown or asked).
    public static func asksForSecret(_ text: String) -> Bool { DrawLines.asksForSecret(text.scalars) }

    /// Markdown links and autolinks replaced by their text (nothing on the
    /// overlay is a link).
    public static func stripLinks(_ text: String) -> String { DrawLines.stripLinks(text.scalars).string }

    /// `text` double-quoted with the escapes the grammar reads (`\\ \" \n \t`).
    public static func quote(_ text: String) -> String { LineGrammar.quote(text.scalars).string }
}
