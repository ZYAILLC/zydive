// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Risk words: the offline check the rules fall back to, and the name floor
/// (a target whose own name is a risk word always asks). Irreversible,
/// high-risk actions only: sending (a form submit sends what was typed),
/// deleting, paying, credentials, leaving a list or a plan, in the eleven
/// languages Freefall covers. A port of Freefall's word lists and readings.
///
/// Text is read after `normalize` (compatibility forms folded, case folded,
/// invisible characters dropped), four ways: as is, without combining marks,
/// and both with Cyrillic and Greek lookalike letters taken as Latin.
/// Normalization and case folding use the system's Unicode tables, which may
/// be newer than Python 3.13's; the words themselves are unchanged.
public enum RiskWords {
    // Each word with the forms an instruction or a button uses, spelled out so
    // a longer word that merely starts the same way ("postcard", "payload",
    // "deleterious", "spending") never matches. Past participles stay out:
    // they name folders and states ("Deleted Items", "Paid").
    static let risky = PyRegex(
        #"\b(send(?:s|ing)?|sent|submit(?:s|ting)?|submissions?|repl(?:y|ies|ying)|forward(?:s|ing)?|"#
            + #"publish(?:es|ing)?|post(?:s|ing)?|tweet(?:s|ing)?|delet(?:e|es|ing|ions?)|remov(?:e|es|ing|al)|"#
            + #"eras(?:e|es|ing|ure)|trash(?:es|ing)?|empty(?:ing)?\s+(?:the\s+)?trash|permanently|"#
            + #"uninstall(?:s|ing)?|format|rm\s+-rf|drop\s+table|buy(?:s|ing)?|purchas(?:e|es|ing)|pay(?:s|ing)?|"#
            + #"payments?|checkout|plac(?:e|es|ing)\s+(?:an?\s+|the\s+|your\s+)?orders?|order\s+now|transfer(?:s|ring)?|"#
            + #"wires?|passwords?|passcodes?|passphrases?|credentials?|(?:api|secret|private)\s+keys?|"#
            + #"unsubscrib(?:e|es|ing)|sign(?:s|ing)?[\s-]*in|log(?:s|ging)?[\s-]*in|logins?|resend(?:s|ing)?|"#
            + #"cancel(?:s|ing|ling)?\s+(?:my\s+|the\s+|your\s+)?(?:subscriptions?|membership|plan|account|order))\b"#,
        [.ignoreCase])

    /// Button names that back out of a dialog. A button in a dialog whose
    /// text is risky asks unless it is one of these.
    static let backsOut = PyRegex(
        #"^(cancel|no|not now|don['’]?t\b.*|keep\b.*|close|back|dismiss|never mind|"#
            + #"cancelar|cerrar|no|annuler|fermer|non|abbrechen|schließen|nein|fechar|não|"#
            + #"отмена|отменить|закрыть|нет|إلغاء|الغاء|إغلاق|اغلاق|لا|रद्द करें|रद्द|बंद करें|नहीं|"#
            + #"取消|关闭|關閉|否|キャンセル|閉じる|いいえ|취소|닫기|아니요|아니오)$"#,
        [.ignoreCase])

    static let mild = PyRegex(
        #"\b(save|download|install|accept|allow|share|invite|reply|forward|close|quit)\b"#, [.ignoreCase])

    // The same list in the other languages: es, fr, de, pt, ru with word
    // boundaries; ar, hi, zh, ja, ko as plain substrings.
    static let riskyWordsI18N =
        "envía|enviar|envia|manda|mandar|borra|borrar|elimina|eliminar|compra|comprar|paga|pagar|publica|publicar|"
        + "transfiere|transferir|suprimir|pago|contraseña|iniciar sesión|darse de baja|darme de baja|"
        + "cancelar (?:la )?suscripción|realizar pedido|enviando|envío|envíos|eliminando|eliminación|borrando|"
        + "pagando|pagos|comprando|contraseñas|suprime|suprimiendo|"  // es
        + "envoie|envoyer|supprime|supprimer|efface|effacer|achète|acheter|paie|paye|payer|publie|publier|transfère|"
        + "transférer|virement|soumettre|retirer|paiement|mot de passe|se connecter|connexion|se désabonner|"
        + "désabonner|se désinscrire|désinscrire|commander|valider la commande|envoyez|envoyant|envoi|supprimez|"
        + "supprimant|suppression|payez|payant|paiements|achetez|achat|effacez|publiez|soumettez|mots de passe|"
        + "connectez-vous|désabonnez-vous|"  // fr
        + "sende|senden|schick|schicke|schicken|lösche|löschen|kaufe|kaufen|bezahle|bezahlen|zahle|zahlen|"
        + "veröffentliche|veröffentlichen|überweise|überweisen|absenden|abschicken|einreichen|entfernen|"
        + "zahlung|passwort|kennwort|anmelden|einloggen|abbestellen|bestellen|zahlungspflichtig bestellen|"
        + "sendet|versenden|versende|verschicken|löscht|löschung|kauft|kauf|bezahlung|zahlungen|passwörter|"
        + "kennwörter|entferne|anmeldung|"  // de
        + "envie|apague|apagar|exclua|excluir|compre|pague|publique|transfira|senha|pagamento|"
        + "finalizar compra|cancelar inscrição|enviando|envio|excluindo|exclusão|apagando|pagando|pagamentos|"
        + "comprando|senhas|remover|removendo|"  // pt
        + "отправь|отправить|удали|удалить|купи|купить|оплати|оплатить|опубликуй|опубликовать|переведи|перевести|"
        + "отправка|удаление|стереть|оплата|пароль|войти|вход|отписаться|заказать|оформить заказ|"
        + "отправки|отправляю|отправлять|отправляет|отправьте|удаления|удаляю|удалять|удаляет|удалите|оплаты|"
        + "оплачиваю|оплатите|покупка|покупки|купите|пароли|пароля|паролем|войдите|отпишитесь|отписка"  // ru
    static let riskyI18N = PyRegex(#"\b("# + riskyWordsI18N + #")\b"#, [.ignoreCase])
    static let riskyI18NPlain = PyRegex(
        "أرسل|ارسل|احذف|امسح|اشتر|ادفع|انشر|حذف|إرسال|ارسال|دفع|شراء|نشر|إزالة|ازالة|حوالة|"
            + "تحويل الأموال|تحويل الاموال|تحويل المبلغ|تحويل مالي|"
            + "كلمة المرور|كلمات المرور|كلمة السر|تسجيل الدخول|إلغاء الاشتراك|الغاء الاشتراك|يرسل|ترسل|"  // ar
            + "भेज|हटा|मिटा|डिलीट|खरीद|भुगतान|सबमिट|जमा करें|पासवर्ड|"
            + "लॉग इन|लॉगिन|साइन इन|सदस्यता रद्द|अनसब्सक्राइब|ऑर्डर करें|"  // hi
            + "发送|删除|购买|付款|支付|发布|转账|提交|登录|登入|密码|退订|取消订阅|下单|移除|清空回收站|清空废纸篓|"
            + "發送|刪除|購買|轉帳|密碼|取消訂閱|"  // zh (simplified, traditional)
            + "送信|送って|削除|購入|支払|投稿|送金|提出|ログイン|サインイン|パスワード|配信停止|購読解除|登録解除|"
            + "注文する|注文を確定|注文確定|消去|"  // ja
            + "보내|전송|삭제|구매|결제|게시|송금|제출|로그인|비밀번호|암호(?!화)|구독 취소|구독취소|수신 거부|수신거부|"
            + "주문하|주문 확정|지우기|제거|탈퇴|보냈|보낼|삭제하|구입|송신")  // ko

    /// Accented words that say something safe but read as a risk word once
    /// their marks are stripped: "pagó" (paid) is not "pago" (payment).
    static let markedSafe = PyRegex(#"\bpagó\b"#)

    /// Invisible characters an app or a page can put inside a word.
    static func isInvisible(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0xAD, 0x34F, 0x61C, 0x115F, 0x1160, 0x17B4, 0x17B5, 0x180B...0x180F, 0x200B...0x200F,
            0x202A...0x202E, 0x2060...0x206F, 0x3164, 0xFE00...0xFE0F, 0xFEFF, 0xFFA0:
            true
        default: false
        }
    }

    /// Cyrillic and Greek letters drawn like Latin ones ("Ѕеnd" reads as Send).
    static let lookalikes: [Unicode.Scalar: Unicode.Scalar] = [
        "а": "a", "в": "b", "е": "e", "ё": "e", "з": "3", "і": "i", "ї": "i", "ј": "j", "к": "k", "м": "m",
        "н": "h", "о": "o", "р": "p", "с": "c", "т": "t", "у": "y", "х": "x", "ѕ": "s", "ԁ": "d", "ԛ": "q",
        "ԝ": "w", "һ": "h", "ӏ": "l", "α": "a", "β": "b", "ε": "e", "η": "n", "ι": "i", "κ": "k", "ν": "v",
        "ο": "o", "ρ": "p", "τ": "t", "υ": "u", "χ": "x", "ϲ": "c", "ϳ": "j",
    ]

    static func lookalikesAsLatin(_ s: Scalars) -> Scalars { s.map { lookalikes[$0] ?? $0 } }

    /// `str.casefold()`: full case folding. Cherokee lowercase folds to the
    /// uppercase letters, as Unicode's CaseFolding.txt has it.
    static func casefold(_ s: String) -> String {
        let m = NSMutableString(string: s)
        CFStringFold(m, .compareCaseInsensitive, nil)
        var out = String.UnicodeScalarView()
        for c in (m as String).unicodeScalars {
            switch c.value {
            case 0xAB70...0xABBF: out.append(Unicode.Scalar(c.value - 0xAB70 + 0x13A0)!)
            case 0x13F8...0x13FD: out.append(Unicode.Scalar(c.value - 8)!)
            default: out.append(c)
            }
        }
        return String(out)
    }

    /// The text as a reader sees it: compatibility forms folded (fullwidth
    /// Ｓｅｎｄ, math 𝐒𝐞𝐧𝐝 and ligatures become Send), case folded (Paßwort
    /// becomes passwort) and invisible characters dropped.
    static func normalize(_ text: String) -> Scalars {
        let nfkc = (text as NSString).precomposedStringWithCompatibilityMapping
        var visible = String.UnicodeScalarView()
        visible.append(contentsOf: nfkc.unicodeScalars.filter { !isInvisible($0) })
        return casefold(String(visible)).scalars
    }

    /// The text without combining marks: "submi̇t" reads as submit.
    static func stripMarks(_ text: Scalars) -> Scalars {
        let nfd = (text.string as NSString).decomposedStringWithCanonicalMapping
        var kept = String.UnicodeScalarView()
        kept.append(contentsOf: nfd.unicodeScalars.filter { $0.properties.generalCategory != .nonspacingMark })
        return (String(kept) as NSString).precomposedStringWithCanonicalMapping.scalars
    }

    /// `text` the four ways the checks read it.
    static func readings(_ text: String) -> [Scalars] {
        let n = normalize(text)
        let s = stripMarks(n)
        return [n, s, lookalikesAsLatin(n), lookalikesAsLatin(s)]
    }

    private static func matches(_ text: Scalars) -> Bool {
        // A search that runs out of time counts as a risk word: more asking.
        for re in [risky, riskyI18N, riskyI18NPlain] where re.search(text) != .noMatch { return true }
        return false
    }

    /// A risk word in `text`. An underscore reads as a space, so the word is
    /// found in an accessibility id such as `send_button`, the only name an
    /// unlabelled icon button has.
    public static func risky(_ text: String) -> Bool {
        let n = normalize(text).map { $0 == "_" ? " " : $0 }
        let unmarked = stripMarks(markedSafe.replacing(in: n.string, with: " ").scalars)
        for t in [n, unmarked] where matches(t) || matches(lookalikesAsLatin(t)) {
            return true
        }
        return false
    }

    /// Whether `name` is a button that backs out of a dialog (Cancel, No, ...).
    public static func backsOut(_ name: String) -> Bool {
        backsOut.search(name) == true
    }

    /// The offline risk level of `text`, `0...levels-1`: the top level for a
    /// risk word, the middle for a mild one (save, download, share, close ...).
    public static func riskLevel(_ text: String, levels: Int = 5) -> Double {
        let top = levels - 1
        if risky(text) { return Double(top) }
        if mild.search(text) != false { return Double(max(1, top / 2)) }
        return 0
    }
}
