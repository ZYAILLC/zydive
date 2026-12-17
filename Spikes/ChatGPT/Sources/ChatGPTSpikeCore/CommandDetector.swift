import Foundation

/// A minimal detector for ZyDive command lines (a small subset of the full
/// grammar, enough to stop the benchmark clock at the first usable action).
public struct DetectedCommand: Sendable, Equatable, Codable {
    public var verb: String
    public var x: Int?
    public var y: Int?
    public var raw: String
}

public enum CommandDetector {
    static let pointVerbs: Set<String> = ["click", "double", "move"]
    static let otherVerbs: Set<String> = ["type", "press", "wait", "scroll", "drag", "say", "ask", "done", "open", "plan"]

    /// Returns the command if `line` is a complete, valid command for a
    /// screenshot of `width` x `height`; prose and invalid lines return nil.
    public static func detect(_ line: String, width: Int, height: Int) -> DetectedCommand? {
        var s = line.trimmingCharacters(in: .whitespaces)
        // Lenient: bullets, numbering, backticks, code fences, smart quotes.
        if s.hasPrefix("```") { return nil }
        s = s.replacingOccurrences(of: "`", with: "")
        for prefix in ["- ", "* ", "• "] where s.hasPrefix(prefix) { s = String(s.dropFirst(prefix.count)) }
        if let r = s.range(of: #"^\d{1,2}[.)]\s+"#, options: .regularExpression) { s.removeSubrange(r) }
        s = s.replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"")
        s = s.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }

        // click(10, 20) form
        if let m = s.firstMatch(of: #/^(click|double|move)\s*\(\s*(-?\d+)\s*,\s*(-?\d+)\s*\)$/#.ignoresCase()) {
            return point(String(m.1).lowercased(), String(m.2), String(m.3), raw: line, width: width, height: height)
        }
        let parts = s.replacingOccurrences(of: ",", with: " ").split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let first = parts.first else { return nil }
        let verb = first.lowercased()
        // Capitalised words that are not followed by a number or quote are prose.
        if first != verb, parts.count > 1, Int(parts[1]) == nil, !parts[1].hasPrefix("\"") { return nil }

        if pointVerbs.contains(verb) {
            guard parts.count >= 3 else { return nil }
            if verb == "click", parts.count > 3 {
                for extra in parts[3...] {
                    let e = extra.lowercased()
                    let ok = ["left", "right", "middle"].contains(e) || e.range(of: #"^x[1-3]$"#, options: .regularExpression) != nil
                    if !ok { return nil }
                }
            } else if parts.count > 3 {
                return nil
            }
            return point(verb, parts[1], parts[2], raw: line, width: width, height: height)
        }
        if otherVerbs.contains(verb) {
            // Reject unclosed quotes so half a string is never typed.
            if s.filter({ $0 == "\"" }).count % 2 != 0 { return nil }
            guard parts.count >= 2 else { return nil }
            return DetectedCommand(verb: verb, x: nil, y: nil, raw: line)
        }
        return nil
    }

    private static func point(_ verb: String, _ xs: String, _ ys: String, raw: String, width: Int, height: Int) -> DetectedCommand? {
        guard let x = Int(xs), let y = Int(ys), x >= 0, y >= 0, x < width, y < height else { return nil }
        return DetectedCommand(verb: verb, x: x, y: y, raw: raw)
    }
}
