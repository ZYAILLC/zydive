// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// A small Markdown subset for the written answer card: headings,
/// paragraphs, bullets, numbered steps, code blocks and rules. Inline `code`
/// and **bold** are left for the view. Links never reach here: the parser
/// turns them into plain text.
public enum AnswerBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case bullet(String)
    case numbered(n: Int, text: String)
    case code(String)
    case rule

    public static func parse(_ text: String) -> [AnswerBlock] {
        var out: [AnswerBlock] = []
        var para: [String] = []
        var code: [String]?
        func flush() {
            if !para.isEmpty {
                out.append(.paragraph(para.joined(separator: " ")))
                para = []
            }
        }
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let c = code {
                    out.append(.code(c.joined(separator: "\n")))
                    code = nil
                } else {
                    flush()
                    code = []
                }
                continue
            }
            if code != nil {
                code?.append(raw)
                continue
            }
            if line.isEmpty {
                flush()
                continue
            }
            if let m = line.range(of: #"^#{1,3}\s+"#, options: .regularExpression) {
                flush()
                out.append(.heading(level: line[m].filter { $0 == "#" }.count, text: String(line[m.upperBound...])))
            } else if line == "---" || line == "***" {
                flush()
                out.append(.rule)
            } else if let m = line.range(of: #"^[-*•]\s+"#, options: .regularExpression) {
                flush()
                out.append(.bullet(String(line[m.upperBound...])))
            } else if let m = line.range(of: #"^\d{1,3}[.)]\s+"#, options: .regularExpression) {
                flush()
                let n = Int(line[m].prefix { $0.isASCII && $0.isNumber }) ?? 1
                out.append(.numbered(n: n, text: String(line[m.upperBound...])))
            } else {
                para.append(line)
            }
        }
        if let c = code { out.append(.code(c.joined(separator: "\n"))) }
        flush()
        return out
    }

    /// Plain text for the Copy button: the answer as written.
    public static func plain(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}
