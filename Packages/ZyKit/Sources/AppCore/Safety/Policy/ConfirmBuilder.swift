import Foundation

/// Builds the confirmation for a line that asks.
///
/// The title is chosen by code from what the action does (`kind`, a
/// password field, a new web site) and filled with the target element's name
/// as accessibility reports it and the app's name, never with a sentence a
/// model wrote: screen content may try to steer the model, so the question
/// the user answers must not be the model's words. What a model wrote (the
/// text to type, a web address) only appears as the preview, capped at 200
/// characters, and never for a password field.
public enum ConfirmBuilder {
    /// Longest preview, in characters.
    public static let maxPreview = 200
    /// Longest element or app name in a title, in characters.
    public static let maxName = 60

    /// The kinds of confirmation, each with its own title, consequence and
    /// button texts in the Island string table.
    public enum Variant: String, Hashable, Sendable, CaseIterable {
        case send, delete, deleteForever, pay, credential, password, quit, site, other
    }

    public static func variant(reason: AskReason, kind: RiskKind?, permanent: Bool) -> Variant {
        switch reason {
        case .secureField: return .password
        case .unfamiliarURL: return .site
        default: break
        }
        switch kind {
        case .send?: return .send
        case .delete?: return permanent ? .deleteForever : .delete
        case .pay?: return .pay
        case .credential?: return .credential
        case .quit?: return .quit
        case .other?, nil: return .other
        }
    }

    /// Every title form: with the target and app, with the app only, bare.
    public enum TitleForm: String, Hashable, Sendable, CaseIterable {
        case title, titleInApp, titleBare
    }

    static func key(_ variant: Variant, _ part: String) -> String { "island.confirm.\(variant.rawValue).\(part)" }

    /// Every key a confirmation can use, with the number of arguments it
    /// takes. A new web site's title never names an element.
    public static var allKeys: [(key: String, args: Int)] {
        Variant.allCases.flatMap { v -> [(key: String, args: Int)] in
            (v == .site ? [] : [(key(v, TitleForm.title.rawValue), 2)]) + [
                (key(v, TitleForm.titleInApp.rawValue), 1), (key(v, TitleForm.titleBare.rawValue), 0),
                (key(v, "consequence"), 0), (key(v, "allow"), 0), (key(v, "refuse"), 0),
            ]
        }
    }

    /// The confirmation for `verdict`, or nil when it does not ask.
    /// - Parameters:
    ///   - appName: the target app's name as the system reports it.
    ///   - now: `SessionClock` seconds; the deadline is `now + timeout`.
    ///   - aiNote: a model's own explanation, shown apart and marked as AI
    ///     written. Never part of the title.
    public static func request(
        for verdict: GateVerdict, appName: String?, now: Double, timeout: Double, aiNote: String? = nil
    ) -> ConfirmRequest? {
        guard case .ask(let reason) = verdict.decision else { return nil }
        let v = variant(reason: reason, kind: verdict.kind, permanent: verdict.permanent)
        // A new web site's title never names it: the host comes from an
        // address the model wrote. It is shown as the target instead.
        let element = v == .site ? "" : clean(verdict.targetName)
        let app = clean(appName ?? "")
        let title: LocalizedText
        if !element.isEmpty, !app.isEmpty {
            title = LocalizedText(key(v, TitleForm.title.rawValue), [element, app])
        } else if !app.isEmpty {
            title = LocalizedText(key(v, TitleForm.titleInApp.rawValue), [app])
        } else {
            title = LocalizedText(key(v, TitleForm.titleBare.rawValue))
        }
        let target = v == .site ? clean(verdict.host ?? "") : element
        var preview: String?
        if !verdict.secure, v != .password {
            if v == .site, let url = verdict.url {
                preview = cap(url, maxPreview)
            } else if let typed = verdict.typed, !typed.isEmpty {
                preview = cap(typed, maxPreview)
            }
        }
        return ConfirmRequest(
            kind: v == .password ? .credential : verdict.kind ?? .other, reason: reason, title: title,
            consequence: LocalizedText(key(v, "consequence")), allowLabel: LocalizedText(key(v, "allow")),
            refuseLabel: LocalizedText(key(v, "refuse")), target: target, appName: app.isEmpty ? nil : app,
            preview: preview, aiNote: aiNote.map { cap($0, maxPreview) }, deadline: now + timeout, timeout: timeout,
            source: verdict.assessment.source)
    }

    /// A name fit for a title: one line, no control or format characters,
    /// at most `maxName` characters.
    static func clean(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var space = false
        for c in text.unicodeScalars {
            let category = c.properties.generalCategory
            if category == .control || category == .format || category == .lineSeparator
                || category == .paragraphSeparator || c.properties.isWhitespace
            {
                space = !out.isEmpty
                continue
            }
            if space { out.append(" ") }
            space = false
            out.append(c)
        }
        return cap(String(out), maxName)
    }

    static func cap(_ text: String, _ n: Int) -> String {
        text.count <= n ? text : String(text.prefix(n - 1)) + "…"
    }
}
