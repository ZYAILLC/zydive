// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// The English grammar (with Freefall's Spanish shortcut phrases), matched
/// before any model call:
///
///     open <app or folder>          -> open "<name>"
///     scroll up|down [N]            -> N notches of 3 lines (default 3)
///     scroll down a [full] page | page down | scroll up 2 pages | half a page
///                                   -> pages of 85% of the frame height
///     next tab | previous tab       -> control+tab | control+shift+tab
///     zoom in | zoom out            -> cmd+= | cmd+-
///     find | go back | go forward | reload | new tab | undo (and Spanish)
///                                   -> cmd+f | cmd+[ | cmd+] | cmd+r | cmd+t | cmd+z
///                                      all but undo only in a known browser
///     press <key chord>             -> press <chord>
///     click | double click | right click   -> at the pointer
///     type <text>                   -> type "<text>"
///     again | a little more         -> within 15 s of a scroll: the same scroll (half)
///     another page | one more page  -> the same scroll within 15 s, else a page down
///     stop | cancel                 -> stop the current task
///
/// Anything else, including a phrase that only looks like one of these
/// ("open the settings and turn on dark mode", "type a reply to Anna"),
/// returns nil and goes to the model.
enum EnglishInstant {
    // Words that make a phrase a task for the model rather than an instant command.
    private static let tasky = InstantRegex(
        #"\b(and|then|in|into|on|onto|to|with|for|from|at|about|after|before|until|so|that|which|if)\b|[,;:!?]"#,
        caseInsensitive: true)
    private static let article = InstantRegex(#"^(a|an|the|my|some|this|that|new)\b"#, caseInsensitive: true)
    private static let openName = InstantRegex(#"^[\w .'&+~/-]+$"#)
    private static let polite: InstantRegex = {
        let brand = NSRegularExpression.escapedPattern(for: Brand.appName.lowercased())
        return InstantRegex(
            #"^(?:please\s+|hey\s+"# + brand + #"[,\s]+|"# + brand + #"[,\s]+|can you\s+|could you\s+)+"#,
            caseInsensitive: true)
    }()
    // For trailing words (also app, folder and key below), match only the last
    // separator and strip the rest.
    private static let pleaseSuffix = InstantRegex(#"\splease[.!]*$"#, caseInsensitive: true)
    private static let openRequest = InstantRegex(#"open\s+(.+)"#, caseInsensitive: true)
    private static let verbSplit = InstantRegex(#"^(\S+)(?:\s+([\s\S]*))?$"#)
    private static let scroll = InstantRegex(
        #"^scroll\s+(up|down)(?:\s+(?:by\s+)?(\d{1,3})(?:\s+(?:times|notches|steps|lines))?|\s+(a\s+(?:little\s+)?bit|a\s+little|a\s+lot|more))?$"#,
        caseInsensitive: true)
    private static let numberWords: [String: Int] = ["a": 1, "one": 1, "1": 1, "two": 2, "three": 3, "four": 4, "five": 5]
    private static let pageScroll = InstantRegex(
        #"^(?:scroll|go|move)\s+(up|down)\s+(?:by\s+)?(?:(half)\s+(?:a\s+|of\s+a\s+)?|(a|one|two|three|four|five|\d{1,2})\s+(?:full\s+|whole\s+|entire\s+)?)(?:page|screen)s?$"#,
        caseInsensitive: true)
    private static let pageKey = InstantRegex(#"^page\s+(up|down)$"#, caseInsensitive: true)
    private static let anotherPage = InstantRegex(
        #"^(?:another|one\s+more|next)\s+(?:full\s+)?(?:page|screen)$|^another(?:\s+one)?$"#, caseInsensitive: true)
    private static let tab = InstantRegex(
        #"^(?:(?:go|switch)\s+to\s+)?(?:the\s+)?(next|previous|prev)\s+tab$"#, caseInsensitive: true)
    private static let zoom = InstantRegex(#"^zoom\s+(in|out)$"#, caseInsensitive: true)
    private static let click = InstantRegex(
        #"^(?:(double|right)[\s-]+)?click(?:\s+(?:here|there|it|that))?$"#, caseInsensitive: true)
    private static let stop = InstantRegex(#"^(?:stop|cancel)(?:\s+(?:it|that|now))?$"#, caseInsensitive: true)
    private static let repeatScroll = InstantRegex(
        #"^(?:(again|once\s+more|one\s+more\s+time|keep\s+going|keep\s+scrolling|scroll\s+more|more)|((?:a\s+)?(?:little|tiny|bit|wee)(?:\s+bit)?\s+more))$"#,
        caseInsensitive: true)
    private static let theOrMy = InstantRegex(#"^(the|my)\s+"#, caseInsensitive: true)
    private static let appSuffix = InstantRegex(#"\s(app|application)$"#, caseInsensitive: true)
    private static let folderSuffix = InstantRegex(#"\sfolder$"#, caseInsensitive: true)
    private static let theKey = InstantRegex(#"^(the\s+)"#, caseInsensitive: true)
    private static let keySuffix = InstantRegex(#"\s(key|keys)$"#, caseInsensitive: true)

    /// Common app shortcuts, English and Spanish, by exact phrasing only:
    /// anything longer ("find Jev on this page", "go back to the inbox") goes
    /// to the model. Each is one key chord, so nothing is typed.
    static let shortcutPhrases: [(name: String, pattern: String)] = [
        (
            "find",
            #"find|find\s+(?:on|in)\s+(?:this\s+|the\s+)?page|(?:open|show)\s+(?:the\s+)?find(?:\s+bar)?"#
                + #"|search\s+(?:on\s+)?(?:this|the)\s+page"#
                + #"|abr[ea]\s+(?:la\s+)?barra\s+de\s+b[uú]squeda|buscar\s+en\s+(?:la|esta)\s+p[aá]gina"#
        ),
        ("back", #"(?:go\s+)?back|go\s+back\s+a\s+page|(?:ir\s+)?atr[aá]s|vuelve\s+atr[aá]s|volver(?:\s+atr[aá]s)?|regresar"#),
        ("forward", #"go\s+forward|(?:ir\s+)?adelante|avanzar"#),  // a bare "forward" could mean an email
        (
            "reload",
            #"(?:reload|refresh)(?:\s+(?:the|this)\s+page)?"#
                + #"|(?:recarga|recargar|actualiza|actualizar)(?:\s+(?:la|esta)\s+p[aá]gina)?"#
        ),
        ("newTab", #"(?:open\s+)?(?:a\s+)?new\s+tab|(?:abr[ea]\s+)?(?:una\s+)?nueva\s+pesta[nñ]a"#),
        ("undo", #"undo(?:\s+(?:that|it|this))?|deshac(?:er|e)(?:\s+eso)?"#),
    ]
    private static let shortcut = InstantRegex(
        "^(?:" + shortcutPhrases.map { "(?<\($0.name)>\($0.pattern))" }.joined(separator: "|") + ")$",
        caseInsensitive: true)

    static func match(_ text: String, _ ctx: InstantContext) -> InstantIntent? {
        let trimmed = text.pyStripped
        if trimmed.unicodeScalars.contains("\n") || text.scalarCount > LineGrammar.maxTypeChars + 16 { return nil }
        // Before stripping sentence punctuation: a final dot or ! may belong
        // to the address. Multi-part requests stay on the model path.
        var request = polite.removingFirst(in: trimmed)
        if let please = pleaseSuffix.search(request), let start = please.start(in: request) {
            request = String(request[..<start]).pyRStripSpace
            if request.hasSuffix(",") { request.removeLast() }
        }
        if let m = openRequest.full(request), let rest = m.group(1) {
            let quoted = unquoted(rest)
            if quoted != nil || !rest.containsSpace {
                var link = InstantLinks.link(quoted ?? rest)
                // A dictated sentence ends in a full stop: "Open Amazon.com."
                // Retry an unquoted bare name without one trailing period and
                // keep the result only when it is an https link. App names
                // win: "Notes." is no host, so it stays an app name below.
                if quoted == nil, rest.hasSuffix("."), !rest.contains(where: { "/#?".contains($0) }),
                    link == nil || link?.hasPrefix("https://") == false,
                    let retry = InstantLinks.link(String(rest.dropLast())), retry.hasPrefix("https://")
                {
                    link = retry
                }
                if let link { return .open(link) }
            }
        }
        let s = request.replacingOccurrences(of: "\u{2019}", with: "'").pyRStrip([" ", ".", "!"]).pyStripped
        if s.isEmpty { return nil }
        let low = s.lowercased()
        // Any whitespace run after the verb, not just a literal space: pasted
        // or dictated text may carry a tab or a nonbreaking space.
        guard let vm = verbSplit.full(s), let verbWord = vm.group(1) else { return nil }
        let verb = verbWord.lowercased()
        let rest = (vm.group(2) ?? "").pyStripped

        // Quoted words are text to act on, never a shortcut ("search 'undo'").
        if !s.contains(where: { "\"'\u{201C}\u{201D}\u{2018}\u{00AB}\u{00BB}".contains($0) }) {
            // Dictation and some keyboards send decomposed accents. Normalise
            // only this copy: text that gets typed stays as it was sent.
            let phrase = low.precomposedStringWithCanonicalMapping.pyLStrip(["\u{A1}", "\u{BF}"]).pyStripped
            if let m = shortcut.full(phrase),
                let name = shortcutPhrases.map(\.name).first(where: { m.group(named: $0) != nil })
            {
                // Not here, and not as anything else either: "open the find
                // bar" must not become `open "find bar"`.
                if name != "undo", !Browsers.isBrowser(ctx.app) { return nil }
                return .press(shortcutKeys(name))
            }
        }

        if verb == "type", !rest.isEmpty {
            let body: String
            if let q = unquoted(rest) {
                body = q
            } else {
                // Unquoted: literal text only when it does not read like a
                // task ("type a reply to Anna" goes to the model).
                body = rest
                if article.search(body) != nil || tasky.search(body) != nil { return nil }
            }
            let b = body.scalars
            if b.isEmpty || b.count > LineGrammar.maxTypeChars || b.contains("\n") || !Py.isPrintable(b) { return nil }
            return .type(body)
        }

        if verb == "open", !rest.isEmpty {
            var name = theOrMy.removingFirst(in: rest).pyStripped
            name = appSuffix.removingFirst(in: name).pyStripped
            let saidFolder = folderSuffix.search(name) != nil
            name = folderSuffix.removingFirst(in: name).pyStripped
            if name.isEmpty || name.scalarCount > Instant.maxOpenNameChars || Py.split(name.scalars).count > 4
                || openName.full(name) == nil || article.search(name) != nil || tasky.search(name) != nil
                || ["tab", "window", "it", "this", "that", "up", "a new tab", "new tab"].contains(name.lowercased())
            {
                return nil
            }
            // A resolver may know the app by another name or spelling; an
            // unknown name goes on unchanged and the Mac side refuses it.
            return .open(ctx.resolver?.resolve(name, folderOnly: saidFolder, tolerance: ctx.nameTolerance) ?? name)
        }

        if let m = scroll.full(low), let dir = m.group(1) {
            let sign = dir == "down" ? 1 : -1
            var notches = Instant.defaultNotches
            if let n = m.group(2) {
                guard let v = instantDigits(n), (1...Instant.maxNotches).contains(v) else { return nil }
                notches = v
            } else if let word = m.group(3) {
                notches = word.contains("lot") ? 8 : word == "more" ? Instant.defaultNotches : 1
            }
            return .scroll(dx: 0, dy: sign * notches * Instant.notchPixels)
        }

        if let m = pageScroll.full(low), let dir = m.group(1) {
            let sign = dir == "down" ? 1.0 : -1.0
            if m.group(2) != nil { return .scrollPages(sign * 0.5) }
            guard let word = m.group(3), let n = numberWords[word] ?? instantDigits(word),
                (1...Instant.maxPages).contains(n)
            else { return nil }
            return .scrollPages(sign * Double(n))
        }

        if let m = pageKey.full(low) {
            return .scrollPages(m.group(1) == "down" ? 1.0 : -1.0)
        }

        if anotherPage.full(low) != nil {
            if let last = ctx.recentScroll { return .repeatScroll(dx: last.dx, dy: last.dy, scale: 1.0) }
            // A bare "another" means nothing without a scroll just before.
            if low.hasPrefix("another"), !low.contains("page"), !low.contains("screen") { return nil }
            return .scrollPages(1.0)
        }

        if let m = tab.full(low) {
            return .press(m.group(1) == "next" ? ["control", "tab"] : ["control", "shift", "tab"])
        }

        if let m = zoom.full(low) {
            return .press(m.group(1) == "in" ? ["cmd", "="] : ["cmd", "-"])
        }

        if verb == "press", !rest.isEmpty {
            var chord = theKey.removingFirst(in: rest)
            chord = keySuffix.removingFirst(in: chord).pyStripped
            let words = Py.split(chord.replacingOccurrences(of: "+", with: " ").scalars).map(\.string)
            guard !words.isEmpty, words.count <= 5, let keys = Keys.parseCombo(words.joined(separator: "+")) else {
                return nil
            }
            return .press(keys)
        }

        if let m = click.full(low) {
            switch m.group(1)?.lowercased() {
            case "double": return .click(button: .left, count: 2)
            case "right": return .click(button: .right, count: 1)
            default: return .click(button: .left, count: 1)
            }
        }

        if stop.full(low) != nil { return .stop }

        if let m = repeatScroll.full(low), let last = ctx.recentScroll {
            return .repeatScroll(dx: last.dx, dy: last.dy, scale: m.group(2) != nil ? 0.5 : 1.0)
        }
        return nil
    }

    static func shortcutKeys(_ name: String) -> [String] {
        switch name {
        case "back": ["cmd", "["]
        case "forward": ["cmd", "]"]
        case "find": ["cmd", "f"]
        case "reload": ["cmd", "r"]
        case "newTab": ["cmd", "t"]
        default: ["cmd", "z"]
        }
    }

    /// The text between matching quotes (straight, single, or curly), or nil.
    static func unquoted(_ raw: String) -> String? {
        let s = raw.pyStripped.scalars
        guard s.count >= 2, let f = s.first, let l = s.last else { return nil }
        if f == l, f == "\"" || f == "'" || f == "\u{201C}" { return Array(s[1..<(s.count - 1)]).string }
        if f == "\u{201C}", l == "\u{201D}" { return Array(s[1..<(s.count - 1)]).string }
        return nil
    }
}

extension String {
    /// Python's `s.rstrip()`.
    var pyRStripSpace: String {
        var s = scalars
        while let last = s.last, Py.isSpace(last) { s.removeLast() }
        return s.string
    }
}
