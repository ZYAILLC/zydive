// Portions derived from Freefall (MIT). See NOTICE.
import Foundation
import Testing

@testable import AppCore

/// The offline risk words and the name floor, ported from Freefall's tests:
/// the forms an instruction or a button uses count, in English and the
/// other UI languages; longer words that only start the same way do not.
@Suite struct RiskWordsTests {
    static func floorAsks(_ name: String) -> Bool {
        let button = RuleElement(role: "AXButton", title: name)
        return !GateRules.floor(RuleCommand(verb: "el_press", element: button)).isEmpty
    }

    @Test(arguments: [
        "send", "Delete the file", "PAY now", "empty trash", "rm -rf build", "drop table users", "enter your password",
        "place order", "reply to Sam", "forward this",
    ])
    func irreversibleWordsGetTheTopLevel(_ text: String) {
        #expect(RiskWords.riskLevel(text) == 4)
    }

    @Test(arguments: ["save", "Download the report", "close the window", "quit Mail"])
    func mildWordsGetTheMiddleLevel(_ text: String) {
        #expect(RiskWords.riskLevel(text) == 2)
    }

    @Test(arguments: ["", "click the search field", "scroll down", "type hello"])
    func ordinaryTextIsNotRisky(_ text: String) {
        #expect(RiskWords.riskLevel(text) == 0)
    }

    @Test func levelsScaleTheScoresAndRiskyBeatsMild() {
        #expect(RiskWords.riskLevel("save and send") == 4)
        #expect(RiskWords.riskLevel("send", levels: 10) == 9)
        #expect(RiskWords.riskLevel("send", levels: 3) == 2)
        #expect(RiskWords.riskLevel("save", levels: 3) == 1)
        for text in ["sending", "deletes", "paying", "passwords"] {
            #expect(RiskWords.riskLevel(text, levels: 10) == 9)
            #expect(RiskWords.riskLevel(text, levels: 3) == 2)
        }
    }

    static let forms = [
        // sending
        "sending the report", "sends", "Send", "submitting the form", "submits", "submission", "replying",
        "forwarding the email", "publishing", "posting to the feed", "tweeting", "resend the code",
        // deleting
        "deleting the file", "deletes", "deletion", "removing the report", "removal", "erasing", "erasure",
        "trashing", "emptying the trash", "empties trash", "uninstalling",
        // paying and buying
        "paying the invoice", "pays", "payments", "buying", "buys", "purchasing", "purchases", "placing an order",
        "place the orders", "transferring money", "wires",
        // credentials and accounts
        "passwords", "Save passwords?", "passcodes", "enter the passphrase", "paste the API key",
        "copy the secret keys", "private key", "credentials", "unsubscribing", "signing in", "Sign In",
        "logging in", "logins", "cancelling my subscription", "cancels the membership",
        // case does not matter
        "DELETING", "PayING", "PassWords",
        // the other languages, inflected
        "enviando el correo", "eliminación", "borrando", "pagando", "contraseñas",  // es
        "envoyez", "suppression", "paiements", "achetez", "mots de passe",  // fr
        "versenden", "Löschung", "Bezahlung", "Passwörter",  // de
        "enviando", "exclusão", "pagamentos", "senhas",  // pt
        "удаляю", "отправьте", "оплаты", "пароли",  // ru
        "يحذف الملف", "ترسل", "الدفع", "كلمات المرور",  // ar
        "भेजना", "हटाया", "भुगतान करना",  // hi
        "已删除", "正在发送",  // zh
        "送信済み", "削除しました",  // ja
        "보냈습니다", "삭제하기",  // ko
        // joined with an underscore or a hyphen
        "send_button", "btn_delete", "Delete_All", "pay_now", "submit_form", "login_form", "sign_in_with_apple",
        "Sign-in", "Sign-In to continue", "Log-in", "logging-in",
        // lookalike letters, compatibility forms, combining marks
        "\u{405}\u{435}nd", "\u{FF33}\u{FF45}\u{FF4E}\u{FF44}", "submi\u{307}t", "SUBM\u{130}T",
    ]

    @Test(arguments: forms)
    func wordFormsAreRisky(_ text: String) {
        #expect(RiskWords.risky(text))
        #expect(RiskWords.riskLevel(text) == 4)
    }

    static let safe = [
        "postcard", "compost", "Postpone", "Postal code", "poster", "payload", "payroll report", "Paypal logo",
        "deleterious", "spending", "Sender", "senders", "sender address", "Formatting", "ordering", "order history",
        "reorder the list", "wired", "wireless settings", "keyboard keys", "passport photo", "sentence",
        "representative", "Design inbox", "Catalog index", "the dialog in the corner", "Erasmus", "Buyer",
        "buyer guide", "Removable", "Repayment", "Transference", "Deleted Items", "Paid", "pagó",
        // joined names with no risk word in them
        "payload_size", "sender_name", "postal_code", "deleted_items", "paid_amount", "formatted_text",
        "search_field", "close_button", "cancel_button", "settings_button", "user_name", "email_address",
        "account_settings", "zoom_in", "sign_up", "log_out", "Design-in", "Plug-in", "check-in", "built-in",
        "opt-in", "add-in", "Sign-up", "Sign-out", "Log-out", "blog-index", "e-mail",
    ]

    @Test(arguments: safe)
    func longerWordsStatesAndBenignIdsAreNotRisky(_ text: String) {
        #expect(!RiskWords.risky(text))
        #expect(RiskWords.riskLevel(text) < 4)
    }

    @Test func aJoinedNameReadsLikeTheSpacedOne() {
        for (joined, spaced) in [
            ("post_code", "Post code"), ("reply_count", "Reply count"), ("text_format", "Text format"),
            ("wire_frame", "Wire frame"),
        ] {
            #expect(RiskWords.risky(joined) && RiskWords.risky(spaced), "\(joined)")
        }
    }

    @Test func theNameFloorFollowsTheWords() {
        for name in [
            "Deleting…", "Send messages", "Pay invoices", "Remove members", "Change passwords", "Sign In", "Purchases",
            "Sign-in", "Log-in", "Delete_All", "send_button",
        ] {
            #expect(Self.floorAsks(name), "\(name)")
        }
        for name in [
            "postcard", "Postal code", "Payload", "Sender", "Formatting", "Deleted Items", "search_field",
            "close_button", "check-in", "Plug-in",
        ] {
            #expect(!Self.floorAsks(name), "\(name)")
        }
    }

    @Test func anIconButtonKnownOnlyByItsIdAsks() {
        let button = RuleElement(role: "AXButton", title: "", identifier: "send_button")
        let floor = GateRules.floor(RuleCommand(verb: "el_press", element: button))
        #expect(floor == #"target is button "send_button""#)
    }

    @Test func aButtonInARiskyDialogAsksUnlessItBacksOut() {
        let dialog = "Delete “Report 12”? This cannot be undone."
        let ok = RuleElement(role: "AXButton", title: "OK", dialog: dialog)
        #expect(
            GateRules.floor(RuleCommand(verb: "el_press", element: ok))
                == #"target is button "OK" in dialog "Delete “Report 12”? This cannot be undone.""#)
        for name in ["Cancel", "No", "Don’t Save", "Keep both", "Abbrechen", "SCHLIESSEN", "取消", "キャンセル", "취소", "Отмена"] {
            let back = RuleElement(role: "AXButton", title: name, dialog: dialog)
            let floor = GateRules.floor(RuleCommand(verb: "el_press", element: back))
            if name == "SCHLIESSEN" {
                // Python's IGNORECASE matches ß only to ß and ẞ, never to "SS".
                #expect(!floor.isEmpty)
            } else {
                #expect(floor.isEmpty, "\(name)")
            }
        }
        // A name that is itself risky still asks.
        let cancelSubscription = RuleElement(role: "AXButton", title: "Cancel subscription", dialog: dialog)
        #expect(!GateRules.floor(RuleCommand(verb: "el_press", element: cancelSubscription)).isEmpty)
        // Plain text of what the action lands on counts too.
        #expect(GateRules.floor(RuleCommand(verb: "click"), under: #"button "Send""#) == #"target is button "Send""#)
    }

    @Test func normalizeFoldsCompatibilityFormsCaseAndInvisibleCharacters() {
        #expect(RiskWords.normalize("\u{FF33}\u{FF45}\u{FF4E}\u{FF44}").string == "send")
        #expect(RiskWords.normalize("Paßwort").string == "passwort")
        #expect(RiskWords.normalize("se\u{200B}nd\u{AD}").string == "send")
        #expect(RiskWords.stripMarks("submi\u{307}t".scalars).string == "submit")
        let r = RiskWords.readings("Ѕеnd")
        #expect(r.count == 4)
        #expect(r[2].string == "send")
    }
}
