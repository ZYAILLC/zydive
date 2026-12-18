import Foundation

/// A request that asks to be shown rather than to have it done: "how do I
/// ...", "where is ...", "teach me ...", 怎么……, 在哪里……, 教我……. Typed or
/// said in a mode that acts, it is answered in guide mode first, and the
/// island offers to do it afterwards; nothing acts on its own.
public enum HowToRequest {
    static let englishStarts = [
        "how do i", "how can i", "how should i", "how do you", "how to", "how would i", "where is", "where are",
        "where do i", "where can i", "where's", "teach me", "show me how",
    ]
    static let chineseWords = ["怎么", "如何", "怎样", "在哪", "教我"]
    /// Asking for it to be done, or not a how-to at all.
    static let englishNot = ["for me", "please do", "do it"]
    static let chineseNot = ["帮我", "替我", "给我做", "怎么回事", "怎么了", "怎么样了"]

    /// Whether `text` asks how or where to do something.
    public static func matches(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !t.isEmpty else { return false }
        if chineseNot.contains(where: t.contains) { return false }
        if englishNot.contains(where: { t.range(of: "\\b\($0)\\b", options: .regularExpression) != nil }) { return false }
        let words = t.replacingOccurrences(of: "’", with: "'")
        if englishStarts.contains(where: { words.hasPrefix($0 + " ") || words == $0 }) { return true }
        return chineseWords.contains(where: t.contains)
    }
}
