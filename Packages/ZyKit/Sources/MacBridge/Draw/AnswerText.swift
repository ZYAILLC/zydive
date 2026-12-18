// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import CoreText

/// The written answer as one attributed string for Core Text: headings,
/// paragraphs, bullets, numbered steps, code and rules from `AnswerBlock`,
/// with inline bold and code. Links become plain text: nothing on the
/// overlay can be clicked, and the model's words never turn into a live link.
struct AnswerText {
    let text: NSAttributedString

    static func make(_ answer: String, accent: CGColor = DrawStyle.cg(DrawColor.primary)) -> AnswerText {
        let out = NSMutableAttributedString()
        let ink = DrawStyle.cg(DrawStyle.cardText)
        let dim = DrawStyle.cg(DrawStyle.cardSecondary)
        func paragraph(_ spacing: CGFloat, indent: CGFloat = 0) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.paragraphSpacing = spacing
            p.headIndent = indent
            p.lineBreakMode = .byWordWrapping
            return p
        }
        func add(_ s: NSAttributedString, style: NSParagraphStyle) {
            if out.length > 0 { out.append(NSAttributedString(string: "\n")) }
            let m = NSMutableAttributedString(attributedString: s)
            m.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: m.length))
            out.append(m)
        }
        for block in AnswerBlock.parse(answer) {
            switch block {
            case .heading(_, let t):
                add(inline(t, font: DrawStyle.headingFont, bold: DrawStyle.headingFont, color: ink), style: paragraph(6))
            case .paragraph(let t):
                add(inline(t, font: DrawStyle.cardFont, bold: DrawStyle.cardBoldFont, color: ink), style: paragraph(8))
            case .bullet(let t):
                let line = NSMutableAttributedString(attributedString: DrawStyle.attributed("•  ", font: DrawStyle.cardBoldFont, color: accent))
                line.append(inline(t, font: DrawStyle.cardFont, bold: DrawStyle.cardBoldFont, color: ink))
                add(line, style: paragraph(5, indent: 14))
            case .numbered(let n, let t):
                let line = NSMutableAttributedString(attributedString: DrawStyle.attributed("\(n).  ", font: DrawStyle.cardBoldFont, color: accent))
                line.append(inline(t, font: DrawStyle.cardFont, bold: DrawStyle.cardBoldFont, color: ink))
                add(line, style: paragraph(5, indent: 20))
            case .code(let t):
                add(DrawStyle.attributed(t, font: DrawStyle.codeFont, color: DrawStyle.cg(0x8FE6FF)), style: paragraph(8, indent: 0))
            case .rule:
                add(DrawStyle.attributed("────────", font: DrawStyle.cardFont, color: dim), style: paragraph(6))
            }
        }
        return AnswerText(text: out)
    }

    /// Inline markdown (bold, italic, code) without links.
    static func inline(_ s: String, font: CTFont, bold: CTFont, color: CGColor) -> NSAttributedString {
        let parsed =
            (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            let intent = run.inlinePresentationIntent ?? []
            let f: CTFont =
                intent.contains(.code) ? DrawStyle.codeFont : (intent.contains(.stronglyEmphasized) ? bold : font)
            out.append(DrawStyle.attributed(piece, font: f, color: color))
        }
        return out
    }

    func height(width: CGFloat) -> CGFloat { DrawStyle.size(text, width: width).height }
}
