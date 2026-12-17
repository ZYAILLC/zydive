// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// What the rules know about text inputs: sensitive field names (the fast
/// path never acts on them), which fields a Return can send from, and which
/// typed text stays one plain line.
public enum FieldRules {
    // MARK: sensitive field names

    // Names of fields that take credentials, payment, identity or recovery
    // details. Matched as substrings of every reading of every name
    // (normalized, case folded, marks stripped, lookalike letters as Latin),
    // so a compound like Kartennummer or Bestätigungscode matches its stem.
    // Broad on purpose: a false match only costs one judge call.
    static let sensitiveLatin =
        // password, user name, sign-in, email, account
        "pass|pwd|kennw|wachtw|hasł|hasl|contrase|senha|mot de passe|mdp|parola|"
        + "user|benutzer|utilisateur|usuari|utilizador|utente|gebruiker|użytkown|uzytkown|nutzer|"
        + "login|log in|logon|sign in|signin|anmeld|einlogg|identifiant|connexion|inloggen|accedi|"
        + "mail|courriel|correo|account|konto|compte|cuenta|conta|conto|rekening|"
        // card, card security code, bank
        + "card|karte|karten|carte|tarjeta|cartão|cartao|carta|kaart|karta|karty|"
        + "cvv|cvc|csc|cvn|cid|cryptogramme|prüfziffer|pruefziffer|iban|swift|routing|sort code|bank|"
        // codes: OTP, verification, security
        + "code|codice|código|codigo|kod|otp|one-time|one time|einmal|"
        + "verif|bestätig|bestatig|vérif|weryfik|controll|"
        + "secur|sécur|segur|sicher|sicur|beveilig|bezpiecz|"
        + "token|secret|geheim|segredo|secreto|private|privat|privé|privad|"
        // crypto wallet recovery
        + "seed|recover|recuper|récupér|wiederherst|herstel|odzysk|ripristin|phrase|mnemonic|wallet|"
        // card expiry and holder
        + "expir|ablauf|gültig|gultig|verval|vencim|caducid|validade|scadenz|ważno|wazno|"
        + "valid thru|valid until|mm/yy|mm / yy|mm/aa|mm/jj|"
        + "holder|inhaber|titulaire|titular|titolare|kaarthouder|posiadacz|"
        // digit and OTP-style boxes
        + "digit|ziffer|chiffre|dígito|digito|cifra|cijfer|cyfr|"
        // phone, address, identity, numbers
        + "phone|telefon|téléphone|teléfono|telefone|telefoon|mobil|handy|cell|"
        + "address|adress|adresse|direcci|endereç|endereco|indirizz|adres|"
        + "birth|geburt|naissance|nacimiento|nascimento|urodz|"
        + "passport|passeport|pasaporte|reisepass|paszport|"
        + "social security|ssn|steuer|fiscal|tax|nif|cpf|dni|pesel|"
        + "number|nummer|numéro|número|numero|numer|"
        // payment
        + "credit|crédit|crédito|kredit|debit|débit|billing|payment|zahlung|paiement|pago|pagamento|pagament|"
        + "płatn|platn|"
        + "auth|2fa|mfa|two-factor|two factor|"
        // more Latin-script languages: password, card, German bank code,
        // security questions
        + "clave|sifre|şifre|sandi|losenord|lösenord|salasana|heslo|jelsz|mat khau|mật khẩu|"
        + "kart|kartu|thẻ|blz|maiden|answer|respuesta|antwort|reponse|réponse"
    static let sensitiveOther =
        // ru
        "карт|код|пароль|парол|пин|пошт|пользоват|логин|учетн|учётн|почт|счет|счёт|банк|телефон|адрес|номер|"
        + "подтвержд|провер|безопасн|срок|действ|держател|владел|восстанов|фраз|секрет|ключ|оплат|платеж|платёж|"
        // ar
        + "بطاق|رمز|كود|كلمة المرور|كلمة السر|مستخدم|حساب|بريد|هاتف|جوال|عنوان|رقم|تحقق|أمان|امان|انتهاء|"
        + "صلاحية|حامل|سري|استرداد|استعادة|عبارة|مفتاح|دفع|"
        // hi
        + "कार्ड|कोड|पासवर्ड|उपयोगकर्ता|यूज़र|यूजर|पिन|खाता|ईमेल|फ़ोन|फोन|मोबाइल|पता|नंबर|संख्या|सत्यापन|"
        + "सुरक्षा|समाप्ति|धारक|ओटीपी|पुनर्प्राप्ति|वाक्यांश|"
        // zh (simplified, traditional)
        + "卡|码|碼|密|用户|用戶|帐|账|帳|户|戶|邮|郵|电话|電話|手机|手機|地址|号|號|验证|驗證|安全|"
        + "有效期|持卡|助记|助記|恢复|恢復|私钥|私鑰|支付|"
        // ja
        + "カード|コード|パスワード|ユーザ|暗証|口座|メール|携帯|住所|番号|認証|確認|セキュリティ|有効期限|"
        + "名義|秘密|復元|リカバリ|シード|フレーズ|"
        // ko
        + "카드|코드|비밀번호|암호|사용자|아이디|계좌|이메일|메일|전화|휴대|주소|번호|인증|확인|보안|유효|만료|"
        + "소유자|명의|복구|시드|문구|비밀"
    static let sensitiveField = PyRegex(
        sensitiveLatin + "|" + sensitiveOther + #"|\b(pin|key|keys|id|ids|dob|otp)\b"#)

    /// Scripts of the languages the word lists cover. A name in any other
    /// script is not understood, so it takes the normal path.
    static let knownScripts = ["LATIN", "CYRILLIC", "ARABIC", "DEVANAGARI", "CJK", "HIRAGANA", "KATAKANA", "HANGUL"]

    private static func isLetter(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
        default: false
        }
    }

    /// True only for a field name the fast path understands and that names
    /// nothing sensitive. Fails closed: digits, fewer than two letters,
    /// letters from a script the lists do not cover, Latin mixed with
    /// Cyrillic (Сard with a Cyrillic С), a risk word or a sensitive stem in
    /// any reading.
    public static func fastNameOK(_ text: String) -> Bool {
        let n = RiskWords.normalize(text)
        let letters = n.filter(isLetter)
        if letters.count < 2 || n.contains(where: { $0.properties.generalCategory == .decimalNumber }) {
            return false
        }
        var scripts = Set<String>()
        for ch in letters {
            let name = ch.properties.name ?? ""
            guard let script = knownScripts.first(where: { name.hasPrefix($0) }) else { return false }
            scripts.insert(script)
        }
        if scripts.contains("LATIN"), scripts.contains("CYRILLIC") { return false }
        if RiskWords.risky(text) { return false }
        // A search that runs out of time counts as sensitive.
        return RiskWords.readings(text).allSatisfy { sensitiveField.search($0) == .noMatch }
    }

    // MARK: typed text

    /// `unicodedata.category(c) == "Cc"`.
    static func isControl(_ c: Unicode.Scalar) -> Bool {
        c.value < 0x20 || (c.value >= 0x7F && c.value <= 0x9F)
    }

    /// One line of plain text: no line break, no control character (Tab,
    /// Escape, backtab ...) and no format character (zero-width, bidi).
    public static func plainLine(_ text: String) -> Bool {
        !text.unicodeScalars.contains { ShellText.isBreak($0) || isControl($0) || Py.isFormat($0) }
    }

    /// Where typed text can first move focus out of the field, or nil: Tab,
    /// backtab, Escape and every other control character but a line break.
    static func leavesFieldAt(_ text: Scalars) -> Int? {
        text.firstIndex { !ShellText.isBreak($0) && isControl($0) }
    }

    /// Tab moves focus mid-text, and a space or line break after it presses
    /// whatever took focus.
    static func tabThenPress(_ text: Scalars) -> Bool {
        guard let i = leavesFieldAt(text) else { return false }
        let rest = text[i...]
        return rest.contains(" ") || ShellText.hasLineBreak(rest)
    }

    // MARK: Return in a text input

    /// Text inputs as macOS reports them. Return in one can send a message,
    /// submit a form or post. "field", "combobox" and "document" are the
    /// names other clients use; kept so the rules read every report.
    static let textInputRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "field", "combobox", "document",
    ]
    /// Single-line inputs, where a search or address field's Return only
    /// searches or opens the address.
    static let singleLineRoles: Set<String> = ["AXTextField", "AXSearchField", "AXComboBox", "field", "combobox"]
    /// Browser address bars, by exact identifier or exact accessible name
    /// (lowercased), never by a word in a label: Safari's and Firefox's
    /// identifiers, the Chromium browsers' name, and Firefox's placeholder.
    static let addressBarIDs: Set<String> = ["web_browser_address_and_search_field", "urlbar-input"]
    static let addressBarNames: Set<String> = ["address and search bar", "search or enter address"]

    /// Document apps (bundle ids, lowercase), where Return in a text area or
    /// document starts a new line, unless it or what is around it reads like
    /// a chat or a terminal. Exact ids: a vendor also ships chat apps.
    static let documentApps: Set<String> = [
        "com.apple.notes", "com.apple.textedit", "com.apple.iwork.pages", "com.microsoft.word", "md.obsidian",
        "net.shinyfrog.bear",
    ]
    /// Code editors also hold AI chat boxes and terminals: only the code
    /// editor itself, named as one, is exempt.
    static let codeEditorApps: Set<String> = [
        "com.apple.dt.xcode", "com.microsoft.vscode",
        "com.todesktop.230313mzl4w4u92",  // Cursor
        "com.jetbrains.intellij", "com.jetbrains.intellij.ce", "com.jetbrains.pycharm", "com.jetbrains.pycharm.ce",
        "com.jetbrains.webstorm", "com.jetbrains.goland", "com.jetbrains.clion", "com.jetbrains.rider",
        "com.jetbrains.rubymine", "com.jetbrains.phpstorm", "com.jetbrains.datagrip", "com.jetbrains.rustrover",
        "com.sublimetext.3", "com.sublimetext.4",
    ]
    static let multilineRoles: Set<String> = ["AXTextArea", "document"]
    /// How a code editor's own text area names itself (Xcode, VS Code and
    /// Cursor, JetBrains), at the start of its name.
    static let codeEditorArea = PyRegex(#"(?i)^(source editor|editor content|editor for)\b"#)
    /// A chat or prompt box: Return sends.
    static let chatLike = PyRegex(
        #"(?i)\b(chat|message|reply|comment|ask|prompt|agent|composer|copilot|assistant|send|question|post|write|input)"#)
    /// A terminal view: Return runs the line.
    static let terminalLike = PyRegex(#"(?i)\b(terminal|console|shell|bash|zsh|fish|powershell|pwsh|cmd|ssh|tty)\b"#)

    private static func lowered(_ s: String) -> String { Py.lower(s.scalars).string }

    static func same(_ a: String, _ b: String) -> Bool { a.unicodeScalars.elementsEqual(b.unicodeScalars) }

    /// A real search field, or a browser's address bar.
    static func searchOrAddressField(_ el: RuleElement) -> Bool {
        let role = el.role ?? ""
        if same(role, "AXSearchField") { return true }
        guard singleLineRoles.contains(where: { same($0, role) }) else { return false }
        if let id = el.identifier {
            let k = lowered(Py.strip(id.unicodeScalars).string)
            if addressBarIDs.contains(where: { same($0, k) }) { return true }
        }
        return el.names.contains { n in addressBarNames.contains { same($0, lowered(n)) } }
    }

    /// A multi-line text area or document where Return starts a new line:
    /// in a document app (`app` is its bundle id), any one; in a code
    /// editor, only the editor itself. Never one that, or whose
    /// surroundings, read like a chat, a prompt or a terminal.
    static func editorTextArea(_ el: RuleElement, app: String?) -> Bool {
        let app = lowered(app ?? "")
        let editor = documentApps.contains { same($0, app) } || codeEditorApps.contains { same($0, app) }
        guard editor, multilineRoles.contains(where: { same($0, el.role ?? "") }) else { return false }
        let around = el.surroundings.map { $0.replacingOccurrences(of: "_", with: " ") }
        if around.contains(where: { chatLike.search($0) != false || terminalLike.search($0) != false }) {
            return false
        }
        if codeEditorApps.contains(where: { same($0, app) }) {
            return el.names.contains { codeEditorArea.search($0) == true }
        }
        return true
    }

    /// A text input whose Return can send or submit: every text input but a
    /// single-line search or address field and, with `app` (the bundle id
    /// of the app it is in), a text area or document in an editor app.
    public static func returnMaySend(_ el: RuleElement?, app: String? = nil) -> Bool {
        guard let el else { return false }
        let role = el.role ?? ""
        guard textInputRoles.contains(where: { same($0, role) }), !searchOrAddressField(el) else { return false }
        return !editorTextArea(el, app: app)
    }
}
