// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Typed text that starts another Freefall agent. A model once retyped a
/// `freefall run --live --yes-live ...` it saw on screen into a terminal and
/// pressed Return. Such a command asks; one that also turns the new agent's
/// checks off is refused.
///
/// This is the rule as Freefall wrote it, kept word for word so it can be
/// compared with Freefall's data. Other agents (this app itself, and other
/// tools' skip-confirmation flags) are recognised by the safety policy, not
/// here.
enum AgentLaunch {
    enum Verdict: Equatable {
        /// Starts an agent with its checks off.
        case deny
        /// Starts an agent.
        case confirm
    }

    private static let breaks = ShellText.breaksClass

    /// `_FREEFALL_AGENT` (`re.I | re.X`).
    static let agent = PyRegex(
        #"""
        (?:\A|(?<=[\s;&|(`'"\#(breaks)]))
        (?:
            (?:[\w.~:%$-]*[\\/])*(?:python[\d.]*|py)(?:\.exe)?['"]?(?:\s+-[\w.]+)*
            \s+-m\s+(?:freefall|freefall)(?:\.cli)?
          | (?:(?:uvx|pipx\s+run|uv\s+(?:tool\s+)?run)\s+)?
            (?:['"][^'"\#(breaks)]*[\\/]|(?:[\w.~:%$-]*[\\/])*)(?:freefall|freefall)(?:-client)?(?:\.exe)?['"]?
        )
        \s+(?:run|serve|connect|mcp)\b
        """#, [.ignoreCase, .verbose])

    /// `_CHECKS_OFF` (`re.I`): `--yes-live`, `--no-confirm` and their
    /// prefixes; `--confirmations off` and `--confirm yes`.
    static let checksOff = PyRegex(
        #"(?<!\S)(?:--y[\w-]*|--no-c[\w-]*|--confirmations(?:\s+|=)['"]?off\b|--confirm(?:\s+|=)['"]?yes\b)"#,
        [.ignoreCase])

    /// Skipped back over before a command start (with any whitespace).
    private static func commandLead(_ c: Unicode.Scalar) -> Bool {
        c == " " || c == "\t" || c == "'" || c == "\"" || c == "(" || c == "`" || Py.isSpace(c)
    }

    /// `[;&|`)]` or a line break: where the command's arguments end.
    private static func commandEnd(_ c: Unicode.Scalar) -> Bool {
        c == ";" || c == "&" || c == "|" || c == "`" || c == ")" || ShellText.isBreak(c)
    }

    /// Separators inside quotes (`'...'`, `"..."` on one line) do not end the
    /// command: they read as spaces.
    static func maskQuoted(_ t: Scalars) -> Scalars {
        var out = t
        var i = 0
        while i < t.count {
            let q = t[i]
            if q == "'" || q == "\"" {
                var j = i + 1
                while j < t.count, t[j] != q, !ShellText.isBreak(t[j]) { j += 1 }
                if j < t.count, t[j] == q {
                    for k in i...j where ";&|`)".unicodeScalars.contains(t[k]) { out[k] = " " }
                    i = j + 1
                    continue
                }
            }
            i += 1
        }
        return out
    }

    /// Whether a shell starts a new command at `text[start]`: the start of
    /// the text or of a line, or after `; & | $(`, also opening a subshell or
    /// a backtick substitution there. Linear.
    static func atCommandPosition(_ text: Scalars, _ start: Int) -> Bool {
        var j = start
        while j > 0, commandLead(text[j - 1]) { j -= 1 }
        if j == 0 || ";&|".unicodeScalars.contains(text[j - 1]) || ShellText.isBreak(text[j - 1]) { return true }
        if text[j - 1] == "$", j < text.count, text[j] == "(" { return true }
        return text[j..<start].contains(where: ShellText.isBreak)
    }

    /// `.deny` when the text runs a Freefall agent with its checks off,
    /// `.confirm` when it runs one at all, else nil. A search that runs out
    /// of time is read as an agent with its checks off (fails closed).
    static func check(_ text: Scalars) -> Verdict? {
        var found: Verdict?
        let variants = [ShellText.dropContinuations(text), ShellText.dropContinuations(ShellText.normalizeForDeny(text))]
        for (n, t) in variants.enumerated() {
            if n == 1, ScalarKey(t) == ScalarKey(variants[0]) { continue }
            let masked = maskQuoted(t)
            guard let matches = agent.matches(t) else { return .deny }
            for m in matches {
                var end = m.upperBound
                while end < masked.count, !commandEnd(masked[end]) { end += 1 }
                let args = Array(t[m.upperBound..<end])
                if atCommandPosition(t, m.lowerBound) {
                    switch checksOff.search(args) {
                    case .match, .timedOut: return .deny
                    case .noMatch: break
                    }
                }
                found = .confirm
            }
        }
        return found
    }
}
