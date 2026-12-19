// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Finds the element a description means in an element table, without any
/// model: names, roles and ordinals only (Freefall's `match_ax`, with
/// Chinese read as substrings and common UI words in both languages).
public enum TargetMatcher {
    /// Below this score nothing counts as found.
    public static let threshold = 0.5

    public struct Match: Sendable {
        public let element: UIElementInfo
        /// 0...1: the share of the description's words the element carries,
        /// adjusted by role.
        public let score: Double
    }

    /// The best element for `description`, or nil when none fits well enough.
    public static func match(_ description: String, in table: ElementTable, threshold: Double = threshold) -> Match? {
        match(TargetQuery(description), among: table.ordered, threshold: threshold)
    }

    /// What the lines around a target say about it. Used only to choose
    /// between elements that fit the description equally well, as when a
    /// sidebar button, a field and a button all say "Search".
    public struct Hint: Sendable, Equatable {
        /// The next line types into it: a text field wins.
        public var typedInto: Bool
        /// The previous line's target: the element nearest to it (other
        /// than that target) wins.
        public var near: PixelRect?

        public init(typedInto: Bool = false, near: PixelRect? = nil) {
            self.typedInto = typedInto
            self.near = near
        }

        public static let none = Hint()
    }

    public static func match(
        _ query: TargetQuery, among elements: [UIElementInfo], threshold: Double = threshold, hint: Hint = .none
    ) -> Match? {
        let scored = elements.map { (rawScore(query, $0), $0) }.filter { $0.0 > 0 }
        guard let best = scored.map(\.0).max(), best >= threshold else { return buttonList(query, among: elements) }
        guard let ordinal = query.ordinal else {
            // Equal matches: what sits in an open menu, popover, sheet or
            // dialog wins (it is on top; the one behind may be covered),
            // then a text field when the next line types into it, then the
            // one nearest the previous line's target, then an enabled one,
            // then the higher one, then the left one.
            let top = scored.max { a, b in
                if a.0 != b.0 { return a.0 < b.0 }
                if (a.1.layer != nil) != (b.1.layer != nil) { return a.1.layer == nil }
                if hint.typedInto {
                    let ta = TargetWords.textRoles.contains(a.1.role)
                    let tb = TargetWords.textRoles.contains(b.1.role)
                    if ta != tb { return !ta }
                }
                if let near = hint.near {
                    let da = distance(a.1.rect, near)
                    let db = distance(b.1.rect, near)
                    if da != db { return da > db }
                }
                if a.1.enabled != b.1.enabled { return !a.1.enabled }
                if a.1.rect.y != b.1.rect.y { return a.1.rect.y > b.1.rect.y }
                return a.1.rect.x > b.1.rect.x
            }!
            return Match(element: top.1, score: min(top.0, 1))
        }
        // Ordinals: among good matches keep the most common role (the rows
        // of results rather than the heading that also says "Results"), then
        // count in reading order.
        let group = scored.filter { $0.0 >= best - 0.15 }
        var counts: [String: Int] = [:]
        for (_, e) in group { counts[e.role, default: 0] += 1 }
        func before(_ a: String, _ b: String) -> Bool {
            let ca = counts[a] ?? 0
            let cb = counts[b] ?? 0
            if ca != cb { return ca < cb }
            let ia = TargetWords.interactive.contains(a) && a != "AXStaticText"
            let ib = TargetWords.interactive.contains(b) && b != "AXStaticText"
            if ia != ib { return !ia }
            return a > b
        }
        guard let role = counts.keys.max(by: before) else { return nil }
        let row = listed(group.map(\.1).filter { $0.role == role }).sorted(by: readingOrder)
        let i = ordinal < 0 ? row.count + ordinal : ordinal - 1
        guard row.indices.contains(i) else { return nil }
        return Match(element: row[i], score: min(best, 1))
    }

    /// "The second result" where the results are push buttons rather than
    /// rows or links (a native list of buttons): the column of buttons right
    /// under a caption that says "results" (结果). Without such a caption
    /// only a single column of buttons counts, and only for a plain "second
    /// row" or "第二项": "result" names results, and a lone column of other
    /// buttons (contacts in a chat, before any search ran) is not them. When
    /// several could be meant, nothing is found rather than a guess.
    static func buttonList(_ query: TargetQuery, among elements: [UIElementInfo]) -> Match? {
        guard let ordinal = query.ordinal, query.words.isEmpty, let roles = query.roles,
            roles.isSubset(of: TargetWords.itemRoles)
        else { return nil }
        var columns: [[UIElementInfo]] = []
        for e in elements.sorted(by: readingOrder) where e.role == "AXButton" && e.rect.width > 0 && e.rect.height > 0 {
            // The same left edge, right under the column's last button.
            if let i = columns.firstIndex(where: { c in
                let last = c[c.count - 1].rect
                let gap = e.rect.y - (last.y + last.height)
                return abs(c[0].rect.x - e.rect.x) <= 8 && gap >= -2 && gap <= max(12, last.height)
            }) {
                columns[i].append(e)
            } else {
                columns.append([e])
            }
        }
        columns = columns.filter { c in c.count >= 2 && Set(c.map { $0.rect.y / 8 }).count == c.count }
        func captioned(_ c: [UIElementInfo]) -> Bool {
            let top = c[0].rect
            return elements.contains { e in
                let bottom = e.rect.y + e.rect.height
                guard e.role != "AXButton", bottom <= top.y + 2, top.y - bottom <= 60, e.rect.x < top.x + top.width,
                    top.x < e.rect.x + e.rect.width
                else { return false }
                let text = TargetWords.normalize([e.title, e.label, e.value].compactMap { $0 }.joined(separator: " "))
                let v = TargetWords.vocabulary(text)
                return v.words.contains("result") || v.chinese.contains("结果")
            }
        }
        let withCaption = columns.filter(captioned)
        let column: [UIElementInfo]
        if withCaption.count == 1 {
            column = withCaption[0]
        } else if withCaption.isEmpty, columns.count == 1, !query.soft.contains(where: Self.namesResults) {
            column = columns[0]
        } else {
            return nil
        }
        let i = ordinal < 0 ? column.count + ordinal : ordinal - 1
        guard column.indices.contains(i) else { return nil }
        return Match(element: column[i], score: threshold + 0.1)
    }

    /// A role word that names search results.
    static func namesResults(_ word: String) -> Bool { word == "result" || word.contains("结果") }

    /// The elements that form one list: the largest column of elements of
    /// about the same left edge and width (results, rows), or the largest
    /// row of about the same height (tabs, a toolbar), whichever is larger;
    /// a column on a tie. Links above the results ("Images", "News") form a
    /// row of their own and are not counted as results.
    static func listed(_ elements: [UIElementInfo]) -> [UIElementInfo] {
        func near(_ a: Int, _ b: Int, _ slack: Int) -> Bool { abs(a - b) <= slack }
        func similar(_ a: Int, _ b: Int) -> Bool { near(a, b, max(8, max(a, b) / 4)) }
        func clusters(_ same: (UIElementInfo, UIElementInfo) -> Bool) -> [[UIElementInfo]] {
            var out: [[UIElementInfo]] = []
            for e in elements.sorted(by: readingOrder) {
                if let i = out.firstIndex(where: { same($0[0], e) }) { out[i].append(e) } else { out.append([e]) }
            }
            return out
        }
        let columns = clusters { near($0.rect.x, $1.rect.x, 8) && similar($0.rect.width, $1.rect.width) }
        let rows = clusters {
            near($0.rect.center.y, $1.rect.center.y, 8) && similar($0.rect.height, $1.rect.height)
        }
        // The first largest in reading order.
        let column = columns.reduce([UIElementInfo]()) { $1.count > $0.count ? $1 : $0 }
        let row = rows.reduce([UIElementInfo]()) { $1.count > $0.count ? $1 : $0 }
        if column.count >= 2, column.count >= row.count { return column }
        if row.count >= 2 { return row }
        return elements
    }

    /// Top to bottom in bands of 8 pixels, then left to right.
    static func readingOrder(_ a: UIElementInfo, _ b: UIElementInfo) -> Bool {
        let ay = Int((Double(a.rect.y) / 8).rounded())
        let by = Int((Double(b.rect.y) / 8).rounded())
        if ay != by { return ay < by }
        return a.rect.x < b.rect.x
    }

    /// Squared gap between two rectangles' edges (0 when they touch or
    /// overlap); the previous target itself counts as farthest (a click
    /// after typing into a field means the button beside it, not the field
    /// again).
    static func distance(_ a: PixelRect, _ b: PixelRect) -> Int {
        if a == b { return Int.max }
        let dx = max(0, max(a.x - (b.x + b.width), b.x - (a.x + a.width)))
        let dy = max(0, max(a.y - (b.y + b.height), b.y - (a.y + a.height)))
        return dx * dx + dy * dy
    }

    /// How well `element` fits `query`, 0...1.
    public static func score(_ query: TargetQuery, _ element: UIElementInfo) -> Double {
        min(rawScore(query, element), 1)
    }

    /// The score before it is capped at 1, so two elements that both fit
    /// fully can still be told apart (the search field for "search box").
    static func rawScore(_ query: TargetQuery, _ element: UIElementInfo) -> Double {
        if element.rect.width <= 0 || element.rect.height <= 0 { return 0 }
        let own = TargetWords.vocabulary(TargetWords.ownText(element))
        var s: Double
        if query.words.isEmpty {
            s = query.roles == nil ? 0 : 0.6
        } else {
            let around = element.ancestor.map { TargetWords.vocabulary(TargetWords.normalize($0)) }
            var hit = 0.0
            for w in query.words {
                var h = wordHit(w, own)
                // The named group it sits in counts for half.
                if h < 1, let around { h = max(h, wordHit(w, around) / 2) }
                hit += h
            }
            s = hit / Double(query.words.count)
        }
        if s > 0 || query.roles != nil, query.soft.contains(where: { wordHit($0, own) >= 1 }) { s += 0.3 }
        if let roles = query.roles {
            s = roles.contains(element.role) ? s + 0.3 : s * 0.5
        }
        // "search box": the search field rather than another field that
        // mentions searching.
        if element.role == "AXSearchField", query.words.contains(where: { $0 == "search" || $0 == "搜索" }) { s += 0.1 }
        if element.role == "AXStaticText" {
            s *= 0.8
        } else if !TargetWords.interactive.contains(element.role) {
            s *= 0.6
        }
        return s
    }

    /// 1 when the element carries the word; partial for part of a Chinese word.
    static func wordHit(_ w: String, _ v: (words: Set<String>, chinese: String)) -> Double {
        if w.unicodeScalars.contains(where: TargetWords.isHan) {
            if v.chinese.contains(w) { return 1 }
            // The longest piece of at least two characters the element shares
            // ("发送消息" and a button "发送": half).
            let common = longestCommon(Array(w), Array(v.chinese))
            return common >= 2 ? Double(common) / Double(w.count) : 0
        }
        if v.words.contains(w) { return 1 }
        // Freefall: a word that starts the other one ("pref" → "preferences").
        if v.words.contains(where: { $0.count > 2 && ($0.hasPrefix(w) || w.hasPrefix($0)) }) { return 1 }
        return 0
    }

    /// Length of the longest common run of characters.
    static func longestCommon(_ a: [Character], _ b: [Character]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var previous = [Int](repeating: 0, count: b.count + 1)
        var best = 0
        for i in 1...a.count {
            var row = [Int](repeating: 0, count: b.count + 1)
            for j in 1...b.count where a[i - 1] == b[j - 1] {
                row[j] = previous[j - 1] + 1
                best = max(best, row[j])
            }
            previous = row
        }
        return best
    }

    /// `button "Send"`: what the model is told it found (role and the
    /// element's first name, never its value: a field's value is what the
    /// user typed). Element names are screen content: data only.
    public static func describe(_ e: UIElementInfo) -> String {
        let role = e.role.hasPrefix("AX") ? String(e.role.dropFirst(2)).lowercased() : e.role.lowercased()
        guard let name = e.names.first else { return role }
        let short = name.count > 60 ? String(name.prefix(60)) + "…" : name
        return "\(role) \"\(short)\""
    }
}
