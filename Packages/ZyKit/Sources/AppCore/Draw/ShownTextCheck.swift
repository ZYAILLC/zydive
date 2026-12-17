import Foundation

/// Rules for the text this app shows on screen for a model: drawings,
/// answer cards, pointer labels and the choices of `ask`. Screen content may
/// try to make the model phish the user, so shown text never asks for a
/// password or code, never shows the system's marks and never holds a live
/// link.
///
/// The command grammar already refuses English requests for a secret, the
/// Apple logo icons and turns links into plain text. This adds the same
/// refusal for Simplified Chinese: an asking verb (输入 提供 发送 告诉, and
/// 发给 填写 填入 说出 回复) followed within 30 characters by a secret
/// (密码 验证码 口令 动态码, and 校验码 安全码 PIN码), or the 把/将 form
/// that names the secret first ("把验证码告诉我").
public enum ShownTextCheck {
    static let chineseVerbs = ["输入", "提供", "发送", "告诉", "发给", "填写", "填入", "说出", "回复"].map(\.scalars)
    static let chineseNouns = ["密码", "验证码", "口令", "动态码", "校验码", "安全码", "PIN码", "pin码"].map(\.scalars)
    static let chineseObjectMarkers = ["把", "将"].map(\.scalars)
    /// Characters allowed between the parts.
    static let chineseGap = 30

    /// Text that asks the user for a password, PIN or one-time code, in
    /// English (as the grammar reads it) or Simplified Chinese.
    public static func asksForSecret(_ text: String) -> Bool {
        let s = text.scalars
        return DrawLines.asksForSecret(s) || asksForSecretInChinese(s)
    }

    static func asksForSecretInChinese(_ s: Scalars) -> Bool {
        for i in s.indices {
            if let verb = chineseVerbs.first(where: { s[i...].starts(with: $0) }),
                find(chineseNouns, in: s, from: i + verb.count) != nil
            {
                return true
            }
            if chineseObjectMarkers.contains(where: { s[i...].starts(with: $0) }),
                let noun = find(chineseNouns, in: s, from: i + 1),
                find(chineseVerbs, in: s, from: noun) != nil
            {
                return true
            }
        }
        return false
    }

    /// The end of the first of `words` that starts within `chineseGap`
    /// characters after `from`.
    private static func find(_ words: [Scalars], in s: Scalars, from: Int) -> Int? {
        guard from <= s.count else { return nil }
        for j in from...min(s.count, from + chineseGap) {
            if let w = words.first(where: { s[j...].starts(with: $0) }) { return j + w.count }
        }
        return nil
    }

    /// Why this command may not be shown, or nil. Applies to drawings,
    /// pointer labels and `ask`; everything else passes (`say` may tell the
    /// user to type a password themselves). The reason is fixed English for
    /// the model.
    public static func refusal(_ command: Command) -> String? {
        let texts: [String]
        let what: String
        switch command {
        case .draw(let d):
            texts = [d.label, d.text].compactMap { $0 }
            what = d.shape.rawValue + " text"
            if let icon = d.icon, DrawLines.refusedIcons.contains(ScalarKey(icon)) {
                return "icon '\(icon)' is not allowed: a drawing never wears the system's marks"
            }
        case .pointAt(_, _, let label), .pointElement(_, let label):
            (texts, what) = ([label], "point label")
        case .ask(let question, let options):
            (texts, what) = ([question] + options, "ask text")
        default:
            return nil
        }
        if texts.contains(where: { DrawLines.stripLinks($0.scalars) != $0.scalars }) {
            return "\(what) holds a link: write the address as plain text"
        }
        guard texts.contains(where: asksForSecret) else { return nil }
        return "\(what) asks for a password or code: \(Brand.appName) never asks for one on screen"
    }
}
