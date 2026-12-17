// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Text from outside the prompt (the user's settings and notes, app names,
/// element names, the model's own earlier lines) made safe to place on one
/// line of a prompt. Lengths count Unicode scalars.
public enum PlainText {
    /// Sequences that could pass for prompt structure: code fences,
    /// chat-template tokens and role tags, heading or quote markers at the
    /// start, separator runs, and bracketed role labels.
    private static let markers: NSRegularExpression = {
        let pattern =
            #"`{3,}|~{3,}|<\|[^|<>]*\|>|</?\s*(?:system|user|assistant|developer|instructions?|tool)\b[^>]*>|"#
            + #"\[/?INST\]|<<\s*/?\s*SYS\s*>>|^[#>\s]+|[-=_*]{3,}|"#
            + #"\[/?\s*(?:system|user|assistant|developer)\s*\]"#
        // The pattern is a constant; a failure here is a programming error.
        return try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }()

    /// One line of the user's own words (a custom instruction, a memory item,
    /// an app note or an app's name): control and invisible format
    /// characters removed, whitespace runs (line breaks included) folded to
    /// one space, and marker sequences removed until none is left, so the
    /// text can only read as the user's words and never as prompt structure.
    /// Empty when nothing but markers was there.
    public static func note(_ text: String) -> String {
        var out = Py.squash(withoutControls(text.scalars)).string
        while true {
            let range = NSRange(out.startIndex..., in: out)
            let replaced = markers.stringByReplacingMatches(in: out, range: range, withTemplate: " ")
            let cleaned = Py.squash(replaced.scalars).string
            if cleaned == out { return cleaned }
            out = cleaned
        }
    }

    /// `note`, capped at `limit` scalars (an ellipsis marks a cut).
    public static func note(_ text: String, limit: Int) -> String {
        let (start, cut) = head(text, limit)
        return cap(note(start), limit, cut: cut)
    }

    /// Any text on one line: control and format characters removed, whitespace
    /// runs folded to one space. Markers are kept (for app text that is shown
    /// as quoted, untrusted data, and for the model's own lines).
    public static func line(_ text: String) -> String {
        Py.squash(withoutControls(text.scalars)).string
    }

    /// `line`, capped at `limit` scalars (an ellipsis marks a cut).
    public static func line(_ text: String, limit: Int) -> String {
        let (start, cut) = head(text, limit)
        return cap(line(start), limit, cut: cut)
    }

    /// Text kept as written except that nothing in it can start a new line:
    /// control and line or paragraph separator characters become spaces and
    /// format characters are dropped. For lines that are already quoted
    /// (element rows), where folding spaces would change the quoted value.
    public static func flat(_ text: String) -> String {
        withoutControls(text.scalars).map { $0.value == 0x2028 || $0.value == 0x2029 ? " " : $0 }.string
    }

    /// Several lines of the user's own text (a task that was pasted with line
    /// breaks): each line made `line`, empty lines at the ends dropped, the
    /// whole capped at `limit` scalars.
    public static func lines(_ text: String, limit: Int) -> String {
        let (start, cut) = head(text, limit)
        var parts = start.split(omittingEmptySubsequences: false) { $0.isNewline }.map { line(String($0)) }
        while parts.last?.isEmpty == true { parts.removeLast() }
        while parts.first?.isEmpty == true { parts.removeFirst() }
        return cap(parts.joined(separator: "\n"), limit, cut: cut)
    }

    /// The first `limit` scalars, with "…" appended when anything was cut.
    /// The result is at most `limit + 1` scalars long.
    public static func cap(_ text: String, _ limit: Int) -> String {
        cap(text, limit, cut: false)
    }

    /// `cap`; `cut` says the text was already shortened before (it then ends
    /// with "…" too, unless it is empty).
    static func cap(_ text: String, _ limit: Int, cut: Bool) -> String {
        let s = text.scalars
        if s.count > limit { return (Array(s.prefix(max(0, limit))) + ["…"]).string }
        return cut && !s.isEmpty ? text + "…" : text
    }

    /// The start of a long text, before the work of cleaning it: room for the
    /// limit plus what cleaning may remove (spaces, controls, markers). Text
    /// past that could never reach the model anyway.
    static func head(_ text: String, _ limit: Int) -> (String, cut: Bool) {
        let room = max(0, limit) * 4 + 256
        guard text.unicodeScalars.count > room else { return (text, false) }
        return (Array(text.unicodeScalars.prefix(room)).string, true)
    }

    /// Control characters (C0, DEL, C1) become spaces, so the words on either
    /// side stay apart; format characters (zero-width spaces and joiners,
    /// bidirectional overrides, the byte order mark) are dropped, so they
    /// cannot hide a marker such as a code fence from the marker pattern.
    static func withoutControls(_ s: Scalars) -> Scalars {
        var out: Scalars = []
        out.reserveCapacity(s.count)
        for c in s {
            let v = c.value
            if v < 0x20 || (v >= 0x7F && v <= 0x9F) {
                out.append(" ")
            } else if Py.isFormat(c) {
                continue
            } else {
                out.append(c)
            }
        }
        return out
    }
}
