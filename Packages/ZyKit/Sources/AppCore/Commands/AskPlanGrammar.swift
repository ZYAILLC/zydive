import Foundation

/// ZyDive's own lines, read before Freefall's grammar:
///
///     ask "question" ["option" "option" ...]   a choice only the user can make
///     plan "step" ["step" ...]                 the steps shown to the user
///
/// `ask` takes no options or 2...4 options; `plan` 1...6 steps of at most
/// 40 width units each (a CJK character counts 2). Text is in the user's
/// language; the command word is always English. A capitalised sentence
/// such as "Ask the user which file" or "Plan: open Safari" is prose.
enum AskPlanGrammar {
    static let maxQuestionChars = 300
    static let maxOptionChars = 60
    static let optionCounts = 2...4
    static let maxSteps = 6
    static let maxStepWidth = 40

    static func parse(_ line: Scalars) -> Parsed? {
        let s = LineGrammar.clean(line)
        guard let m = LineGrammar.verbMatch(s) else { return nil }
        let word = m.word
        let verb = Py.lower(word)
        let isAsk = verb == Scalars("ask")
        guard isAsk || verb == Scalars("plan") else { return nil }
        var rest = Py.strip(m.rest)
        if rest.first == ":" { rest = Py.strip(rest.dropFirst()) }
        let opensQuote = rest.first == "\"" || rest.first == "'"
        if LineGrammar.firstUpper(word), !opensQuote { return nil }
        func bad(_ reason: String) -> Parsed { .rejected(raw: s, reason: reason) }
        let usage =
            isAsk
            ? "ask needs quoted text: ask \"question\" or ask \"question\" \"option 1\" \"option 2\""
            : "plan needs quoted steps: plan \"step 1\" \"step 2\""
        let tokens: [Scalars]
        switch DrawLines.tokens(rest) {
        case .success(let t): tokens = t
        case .failure: return bad("unterminated quoted string")
        }
        guard !tokens.isEmpty, tokens.allSatisfy(LineGrammar.quoted) else { return bad(usage) }
        let texts = tokens.map { Py.squash(LineGrammar.unquote($0)) }
        let command: Command
        if isAsk {
            let question = texts[0], options = Array(texts.dropFirst())
            guard !question.isEmpty, question.count <= maxQuestionChars, Py.isPrintable(question) else {
                return bad("ask question must be 1-\(maxQuestionChars) printable chars on one line")
            }
            guard options.isEmpty || optionCounts.contains(options.count) else {
                return bad("ask takes no options or \(optionCounts.lowerBound)-\(optionCounts.upperBound) options")
            }
            for o in options where o.isEmpty || o.count > maxOptionChars || !Py.isPrintable(o) {
                return bad("ask options must be 1-\(maxOptionChars) printable chars on one line")
            }
            if Set(options.map(ScalarKey.init)).count != options.count { return bad("ask options must differ") }
            if texts.contains(where: DrawLines.asksForSecret) {
                return bad("ask text asks for a password or code: \(Brand.appName) never asks for one")
            }
            command = .ask(question: question.string, options: options.map(\.string))
        } else {
            guard texts.count <= maxSteps else { return bad("plan takes 1-\(maxSteps) steps") }
            for t in texts where t.isEmpty || displayWidth(t) > maxStepWidth || !Py.isPrintable(t) {
                return bad("plan steps must be short: at most \(maxStepWidth) width units (a CJK character counts 2)")
            }
            command = .plan(steps: texts.map(\.string))
        }
        var canonical: Scalars = isAsk ? "ask".scalars : "plan".scalars
        for t in texts { canonical += [" "] + LineGrammar.quote(t) }
        return .command(command, raw: canonical, source: canonical == s ? nil : s)
    }

    /// Display width: East Asian wide and fullwidth characters count 2,
    /// combining marks and format characters 0, everything else 1.
    static func displayWidth(_ s: Scalars) -> Int {
        s.reduce(0) { $0 + width($1) }
    }

    private static let wide: [ClosedRange<UInt32>] = [
        0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA000...0xA4CF,
        0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1F300...0x1F64F,
        0x1F900...0x1F9FF, 0x20000...0x2FFFD, 0x30000...0x3FFFD,
    ]

    private static func width(_ c: Unicode.Scalar) -> Int {
        let v = c.value
        if v < 0x300 { return 1 }
        switch c.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format: return 0
        default: break
        }
        return wide.contains { $0.contains(v) } ? 2 : 1
    }
}
