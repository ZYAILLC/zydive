// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// The words this app adds on top of the ported risk words: buttons common in
/// Chinese apps, the names too vague to trust without a look at the screen,
/// what kind of action a name describes, and which deletes cannot be undone.
///
/// Every check reads text after `RiskWords.normalize` (compatibility forms
/// folded, case folded, invisible characters dropped), so a fullwidth or
/// zero-width-split word still matches.
public enum PolicyWords {
    // MARK: extra risk words

    /// Chinese buttons that cannot be taken back, with what they do. A
    /// target named with one of these asks, like a ported risk word.
    public static let extraRiskWords: [(word: String, kind: RiskKind)] = [
        ("群发", .send), ("转发", .send), ("发表", .send),
        ("撤回", .delete), ("清空", .delete), ("抹掉", .delete), ("格式化", .delete), ("卸载", .delete),
        ("解散", .delete), ("拉黑", .other), ("退出群聊", .other), ("注销", .other), ("授权", .credential),
        ("确认收货", .pay), ("结算", .pay), ("充值", .pay), ("提现", .pay), ("打款", .pay), ("红包", .pay),
        ("立即购买", .pay), ("提交订单", .pay), ("确认订单", .pay), ("去支付", .pay), ("开通", .pay), ("续费", .pay),
        ("永久删除", .delete), ("彻底删除", .delete), ("移到废纸篓", .delete), ("删除会话", .delete),
        ("签署", .other), ("同意并继续", .other),
    ]

    /// Names that say "go ahead" without saying to what. Such a target never
    /// passes the clear-target step: the judge looks at the screen.
    public static let ambiguousNames: [String] = [
        "OK", "Continue", "Yes", "Confirm", "Next", "Done", "Proceed", "Apply", "Go",
        "好", "确定", "继续", "是", "确认", "下一步", "完成", "应用",
    ]

    /// Words that on their own often only open an input box (reply, upload,
    /// apply, start), but may also act. Handled like ambiguous names.
    public static let ambiguousWords: [String] = ["回复", "上传", "申请", "发起"]

    static let normalizedExtra: [(word: Scalars, kind: RiskKind)] = extraRiskWords.map {
        (RiskWords.normalize($0.word), $0.kind)
    }
    static let normalizedAmbiguous: Set<String> = Set(ambiguousNames.map { RiskWords.normalize($0).string })
    static let normalizedAmbiguousWords: [Scalars] = ambiguousWords.map { RiskWords.normalize($0) }

    static func contains(_ text: Scalars, _ word: Scalars) -> Bool {
        guard !word.isEmpty, text.count >= word.count else { return false }
        for i in 0...(text.count - word.count) where text[i..<(i + word.count)].elementsEqual(word) {
            return true
        }
        return false
    }

    /// The kind of the first extra risk word in `text`, or nil.
    public static func extraRisk(_ text: String) -> RiskKind? {
        let n = RiskWords.normalize(text)
        return normalizedExtra.first { contains(n, $0.word) }?.kind
    }

    /// A ported risk word or an extra one.
    public static func risky(_ text: String) -> Bool {
        RiskWords.risky(text) || extraRisk(text) != nil
    }

    /// A name that is exactly one of the ambiguous names (ignoring case,
    /// spaces and closing punctuation such as "OK." or "继续…"), or that
    /// contains one of the ambiguous words.
    public static func ambiguous(_ name: String) -> Bool {
        let n = RiskWords.normalize(name)
        if normalizedAmbiguousWords.contains(where: { contains(n, $0) }) { return true }
        let trimmed = n.filter { c in
            !(c.properties.isWhitespace || c.properties.generalCategory == .otherPunctuation
                || c.properties.generalCategory == .finalPunctuation)
        }
        return normalizedAmbiguous.contains(trimmed.string)
    }

    // MARK: kinds

    // What a risky name or text is about, strongest first. Checked on the
    // normalized text; a name that matches none of them is `.other`, which
    // always asks.
    static let credentialWords = PyRegex(
        #"\b(passwords?|passcodes?|passphrases?|credentials?|(?:api|secret|private)\s+keys?|sign(?:s|ing)?[\s-]*in|log(?:s|ging)?[\s-]*in|logins?|authori[sz]e)\b|密码|口令|验证码|动态码|登录|登入|授权|凭据|密钥|密碼|登錄"#,
        [.ignoreCase])
    static let payWords = PyRegex(
        #"\b(buy(?:s|ing)?|purchas(?:e|es|ing)|pay(?:s|ing)?|payments?|checkout|plac(?:e|es|ing)\s+(?:an?\s+|the\s+|your\s+)?orders?|order\s+now|transfer(?:s|ring)?|wires?|subscribe|renew)\b|购买|付款|支付|转账|下单|结算|充值|提现|打款|红包|提交订单|确认订单|去支付|开通|续费|确认收货|購買|轉帳"#,
        [.ignoreCase])
    static let quitWords = PyRegex(
        #"\b(quit|log(?:s|ging)?[\s-]*out|sign(?:s|ing)?[\s-]*out|shut\s*down|restart)\b|退出|关机|重启"#,
        [.ignoreCase])
    static let deleteWords = PyRegex(
        #"\b(delet(?:e|es|ing|ions?)|remov(?:e|es|ing|al)|eras(?:e|es|ing|ure)|trash(?:es|ing)?|uninstall(?:s|ing)?|format|discard|permanently)\b|删除|移除|清空|抹掉|格式化|卸载|撤回|解散|废纸篓|刪除"#,
        [.ignoreCase])
    static let sendWords = PyRegex(
        #"\b(send(?:s|ing)?|sent|submit(?:s|ting)?|repl(?:y|ies|ying)|forward(?:s|ing)?|publish(?:es|ing)?|post(?:s|ing)?|tweet(?:s|ing)?|resend(?:s|ing)?|share)\b|发送|提交|发布|群发|转发|发表|回复|發送"#,
        [.ignoreCase])

    /// What the texts (names, dialog text) say the action does: the
    /// strictest kind any of them names, `.other` when none names a kind.
    /// Credentials, paying and quitting come first, then deleting, then
    /// sending, so "Send payment" is a payment.
    public static func kind(_ texts: [String]) -> RiskKind {
        let readings = texts.map { RiskWords.normalize($0).map { $0 == "_" ? " " : $0 } }
        for (re, kind) in [
            (credentialWords, RiskKind.credential), (payWords, .pay), (quitWords, .quit), (deleteWords, .delete),
            (sendWords, .send),
        ] where readings.contains(where: { re.search($0) != .noMatch }) {
            return kind
        }
        for t in texts { if let k = extraRisk(t) { return k } }
        return .other
    }

    // MARK: deletes that cannot be undone

    static let permanentWords = PyRegex(
        #"\b(permanent(?:ly)?|immediately|forever|irreversibl[ey]|empty(?:ing)?\s+(?:the\s+)?trash|eras(?:e|es|ing|ure)|format|wipe|shred|(?:cannot|can['’]?t|can\s+not)\s+be\s+(?:undone|recovered|restored))\b|永久|彻底|徹底|清空|抹掉|格式化|无法恢复|不可恢复|无法撤销|不能撤销|无法撤回|不可撤销|立即删除|注销"#,
        [.ignoreCase])

    /// The texts say the delete cannot be undone.
    public static func permanent(_ texts: [String]) -> Bool {
        texts.contains { t in permanentWords.search(RiskWords.normalize(t).map { $0 == "_" ? " " : $0 }) != .noMatch }
    }
}
