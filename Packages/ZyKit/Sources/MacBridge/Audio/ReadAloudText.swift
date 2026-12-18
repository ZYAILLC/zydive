import AppCore
import Foundation

/// What reading aloud says for a piece of text the task showed: the first
/// paragraph only, as plain words.
///
/// Markdown is flattened (headings, bullets and emphasis marks go, code
/// blocks are never read), links are read as their text and bare web
/// addresses are left out. The result is cut at a sentence end so a long
/// first paragraph does not keep talking.
public enum ReadAloudText {
    /// The most characters read for one piece of text.
    public static let maxCharacters = 400

    /// The words to read for `text`, or nil when nothing is worth reading.
    public static func spoken(_ text: String) -> String? {
        let linkless = CommandParser.stripLinks(text)
        guard let first = firstParagraph(of: linkless) else { return nil }
        let plain = flatten(first)
        guard !plain.isEmpty, plain.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        return cut(plain, at: maxCharacters)
    }

    /// The text of an answer card drawn on the overlay (`answer "text" ...`),
    /// from the drawing line the task engine reports; nil for every other
    /// drawing and for an answer card without text.
    public static func answerText(fromDrawLine line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("answer") else { return nil }
        if let parsed = CommandParser.parse(trimmed, width: nil, height: nil)?.parsed {
            guard case .draw(let d) = parsed.command, d.shape == .answer else { return nil }
            return d.text.flatMap { $0.isEmpty ? nil : $0 }
        }
        // `answer "text" #N` needs the element table to parse; the text is
        // still the first quoted string of the line.
        guard trimmed.dropFirst("answer".count).first == " " else { return nil }
        return firstQuoted(in: trimmed).flatMap { $0.isEmpty ? nil : $0 }
    }

    // MARK: - Pieces

    /// The first paragraph; when the text has none (only a heading or a
    /// list), its first heading, bullet or step.
    static func firstParagraph(of text: String) -> String? {
        let blocks = AnswerBlock.parse(text)
        for block in blocks {
            if case .paragraph(let p) = block { return p }
        }
        for block in blocks {
            switch block {
            case .heading(_, let t), .bullet(let t), .numbered(_, let t): return t
            case .paragraph, .code, .rule: continue
            }
        }
        return nil
    }

    /// Emphasis and code marks removed, web addresses left out, spaces collapsed.
    static func flatten(_ text: String) -> String {
        var s = text
        for mark in ["**", "__", "~~", "`"] { s = s.replacingOccurrences(of: mark, with: "") }
        s = s.replacingOccurrences(of: #"(?i)\b(?:https?://|www\.)\S+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"^\s*>\s*"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        // Spaces left in front of punctuation by a removed address.
        s = s.replacingOccurrences(of: #" +([,.;:!?，。；：！？、])"#, with: "$1", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// At most `limit` characters, ending at the last sentence end inside the
    /// limit when there is one, otherwise at the last space.
    static func cut(_ text: String, at limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = String(text.prefix(limit))
        let enders: Set<Character> = [".", "!", "?", "。", "！", "？", "；", ";"]
        if let end = head.lastIndex(where: { enders.contains($0) }), head.distance(from: head.startIndex, to: end) >= limit / 3 {
            return String(head[...end])
        }
        if let space = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: space) >= limit / 3 {
            return String(head[..<space]) + "…"
        }
        return head + "…"
    }

    /// The first double-quoted string, reading the escapes the command
    /// grammar writes (`\\ \" \n \t`).
    static func firstQuoted(in line: String) -> String? {
        guard let open = line.firstIndex(of: "\"") else { return nil }
        var out = ""
        var i = line.index(after: open)
        while i < line.endIndex {
            let c = line[i]
            if c == "\"" { return out }
            if c == "\\" {
                let next = line.index(after: i)
                guard next < line.endIndex else { return nil }
                switch line[next] {
                case "n": out.append("\n")
                case "t": out.append("\t")
                default: out.append(line[next])
                }
                i = line.index(after: next)
                continue
            }
            out.append(c)
            i = line.index(after: i)
        }
        return nil
    }
}
