import Foundation
import Testing

@testable import AppCore

/// Passwords, codes, keys and card numbers spoken along with a request are
/// hidden before History keeps it; ordinary requests stay as they were.
@Suite struct HistoryRedactionTests {
    func hidden(_ text: String) -> (String, Bool) {
        let r = HistoryRedaction.redact(text)
        return (r.text, r.redacted)
    }

    @Test func aPasswordAfterItsNameIsHidden() {
        let cases: [(String, String)] = [
            ("Log in to Gmail with password hunter2 then open the inbox", "hunter2"),
            ("my password is correct horse, and then sign in", "horse"),
            ("Use the PIN 4821 to unlock", "4821"),
            ("password: Tr0ub4dor&3", "Tr0ub4dor"),
            ("set password=s3cr3t-value please", "s3cr3t"),
            ("Enter verification code 551 902", "551"),
            ("the api key is AbCdEf123 for the vendor", "AbCdEf123"),
            ("change my password to Spring2024!", "Spring2024"),
        ]
        for (text, secret) in cases {
            let (out, redacted) = hidden(text)
            #expect(redacted, "\(text)")
            #expect(!out.contains(secret), "\(text) -> \(out)")
            #expect(out.contains(HistoryRedaction.mask), "\(text) -> \(out)")
        }
    }

    @Test func theRestOfTheRequestStays() {
        let (out, _) = hidden("Log in to Gmail with password hunter2 then open the inbox")
        #expect(out.hasPrefix("Log in to Gmail with password"))
        #expect(out.hasSuffix("then open the inbox"))
        let (colon, _) = hidden("password: Tr0ub4dor&3")
        #expect(colon == "password: •••")
    }

    @Test func keysAndTokensAreHiddenWherever() {
        let cases = [
            "add sk-proj-abcdefghijklmnop1234 to the config",
            "paste ghp_ABCDEFGHIJKLMNOPQRSTUV1234 into the box",
            "token eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0",
            "store a1b2c3d4e5f6a7b8c9d0e1f2 somewhere",
            "AIzaSyA1234567890abcdefghij in Settings",
        ]
        for text in cases {
            let (out, redacted) = hidden(text)
            #expect(redacted, "\(text)")
            #expect(!out.contains("abcdefghijklmnop1234"))
            #expect(!out.contains("ABCDEFGHIJKLMNOPQRSTUV1234"))
            #expect(!out.contains("eyJhbGciOiJIUzI1NiJ9"))
            #expect(!out.contains("a1b2c3d4e5f6a7b8c9d0e1f2"))
            #expect(!out.contains("AIzaSyA1234567890"))
        }
    }

    @Test func cardNumbersAreHidden() {
        let (out, redacted) = hidden("pay with 4111 1111 1111 1111 on the checkout page")
        #expect(redacted)
        #expect(!out.contains("1111"))
        #expect(out.contains("on the checkout page"))
    }

    @Test func chineseSecretsAreHidden() {
        let cases: [(String, String)] = [
            ("登录邮箱，密码是abc12345然后打开收件箱", "abc12345"),
            ("验证码：382910", "382910"),
            ("我的支付密码为 667788，帮我付款", "667788"),
            ("用口令 Zx9!kq 登录", "Zx9!kq"),
        ]
        for (text, secret) in cases {
            let (out, redacted) = hidden(text)
            #expect(redacted, "\(text)")
            #expect(!out.contains(secret), "\(text) -> \(out)")
        }
        let (kept, _) = hidden("登录邮箱，密码是abc12345然后打开收件箱")
        #expect(kept.hasSuffix("然后打开收件箱"))
    }

    @Test func ordinaryRequestsAreKeptAsTheyAre() {
        let cases = [
            "Reply to Lin Yue, Thursday 3 pm works, then add it to my calendar",
            "Reset my password in Settings",
            "Sort desktop screenshots by date",
            "Export the quote as a PDF",
            "Open https://example.com/docs/getting-started in Safari",
            "帮我把报价单导出成 PDF",
            "忘记密码了，打开找回页面",
            "Call 555 1234 tomorrow",
        ]
        for text in cases {
            let (out, redacted) = hidden(text)
            #expect(!redacted, "\(text) -> \(out)")
            #expect(out == text, "\(text) -> \(out)")
        }
    }

    @Test func textIsOneLineWithinTheLimit() {
        let r = HistoryRedaction.redact("first\nsecond\t\u{202E}third", limit: 14)
        #expect(!r.text.contains("\n"))
        #expect(!r.text.unicodeScalars.contains("\u{202E}"))
        #expect(r.text.count <= 14)
        #expect(r.text.hasPrefix("first second"))
    }
}
