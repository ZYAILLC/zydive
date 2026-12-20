// Portions derived from Freefall (MIT). See NOTICE.
import ApplicationServices
import Foundation

/// The accessibility attributes of one text element that typing needs, as
/// closures so the rules below can be tested without an app.
struct AXTextField {
    var isSecure: Bool
    var readValue: () -> String?
    var isSettable: (String) -> Bool
    var set: (String, String) -> AXOutcome
    var readRange: () -> NSRange? = { nil }
    var setRange: (NSRange) -> AXOutcome = { _ in .refused }

    init(_ node: any AXInputNode) {
        isSecure = node.isSecure
        readValue = { node.value }
        isSettable = { node.isSettable($0) }
        set = { node.setText($0, $1) }
        readRange = { node.selectedRange }
        setRange = { node.setSelectedRange($0) }
    }

    init(
        isSecure: Bool = false, readValue: @escaping () -> String?, isSettable: @escaping (String) -> Bool,
        set: @escaping (String, String) -> AXOutcome
    ) {
        self.isSecure = isSecure
        self.readValue = readValue
        self.isSettable = isSettable
        self.set = set
    }
}

/// How long to wait for a text write to show up when read back.
struct TextSettle {
    /// Seconds to wait for the text to read back (200 ms).
    var timeout: Double = 0.2
    /// Blocking sleep on the input queue, in seconds.
    var sleep: (Double) -> Void = { usleep(useconds_t(max(0, $0) * 1_000_000)) }

    /// Polls the value every 10 ms until `accept` holds or the time is up.
    func wait(_ field: AXTextField, until accept: (String) -> Bool) -> String? {
        let polls = max(0, Int((timeout * 100).rounded()))
        for attempt in 0...polls {
            if let v = field.readValue(), accept(v) { return v }
            if attempt < polls { sleep(0.01) }
        }
        return nil
    }
}

/// The result of putting text in through accessibility.
enum TextWrite: Equatable {
    /// The text is there; `selected` tells whether it went in as the
    /// selected text (true) or as the whole value (false).
    case verified(selected: Bool)
    /// The app accepted (or did not answer) a write that could not be read
    /// back. Never followed by another write or by typed keys.
    case unverified
    /// The element takes no accessibility writes; typing keys is next.
    case notPossible
}

/// Typing through accessibility: write the selected text, else the whole
/// value, and read it back. A write that left the field in an unexpected
/// state ends it: trying another way could put the text in twice. A write
/// the app accepted without changing anything is followed by the next way.
enum TextEntry {
    static func insert(_ text: String, into field: AXTextField, settle: TextSettle) -> TextWrite {
        guard !text.isEmpty else { return .notPossible }
        let before = field.isSecure ? "" : (field.readValue() ?? "")
        // 1) Replace the selection (inserts at the caret, like typing).
        if field.isSettable(kAXSelectedTextAttribute) {
            switch field.set(kAXSelectedTextAttribute, text) {
            case .refused:
                break
            case .ambiguous:
                return .unverified
            case .done:
                // A password field is never read back.
                if field.isSecure { return .verified(selected: true) }
                if settle.wait(field, until: { didInsert(text, before: before, after: $0, requireCountIncrease: false) }) != nil {
                    return .verified(selected: true)
                }
                // Chrome's page fields answer "done" and change nothing.
                // Only a value that reads exactly as before goes on to the
                // whole value, which is written as one text, not appended.
                guard field.readValue() == before else { return .unverified }
            }
        }
        // 2) Set the whole value. Empty Chromium/Electron `contenteditable`
        // fields report "\n" as their empty value; drop it so the text does
        // not start with a stray newline.
        guard field.isSettable(kAXValueAttribute) else { return .notPossible }
        let next = (before == "\n" || before == "\r\n") && !text.hasPrefix("\n") ? text : before + text
        switch field.set(kAXValueAttribute, next) {
        case .refused:
            return .notPossible
        case .ambiguous:
            return .unverified
        case .done:
            if field.isSecure { return .verified(selected: false) }
            if settle.wait(field, until: { didInsert(text, before: before, after: $0, requireCountIncrease: true) }) != nil {
                return .verified(selected: false)
            }
            return .unverified
        }
    }

    static func normalize(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
    }

    static func occurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var start = haystack.startIndex
        while let range = haystack.range(of: needle, range: start..<haystack.endIndex) {
            count += 1
            start = range.upperBound
        }
        return count
    }

    /// True when `after` reflects inserting `text` into `before`, allowing
    /// editor normalization (Chromium reports "\n" when empty, NBSP spaces).
    static func didInsert(_ text: String, before: String, after: String, requireCountIncrease: Bool) -> Bool {
        let t = normalize(text)
        guard !t.isEmpty else { return false }
        let b = normalize(before), a = normalize(after)
        guard a != b, a.contains(t) else { return false }
        if requireCountIncrease, b.contains(t) {
            return occurrences(of: t, in: a) > occurrences(of: t, in: b)
        }
        return true
    }
}

/// A `press cmd+a` that was checked in the field: everything is selected.
/// Only the very next command may use it, to replace the field's text.
struct SelectedAll {
    let pid: pid_t
    let field: AXTextField
    /// Whether the focus is still on that field (and, for `type #N`, whether
    /// the requested element is that field).
    let matchesFocus: ((any AXInputNode)?) -> Bool
    let range: NSRange
    /// Detects edits without keeping the field's text.
    let valueHash: Int

    enum Failure: Error, Equatable {
        case stale
        case unverified
    }

    /// Selects everything in the field through accessibility and checks
    /// that the selection took. A background app may ignore a posted cmd+a.
    static func make(field: AXTextField, pid: pid_t, matchesFocus: @escaping ((any AXInputNode)?) -> Bool) -> Result<SelectedAll, Failure> {
        guard !field.isSecure, matchesFocus(nil), let value = field.readValue() else { return .failure(.stale) }
        let range = NSRange(location: 0, length: value.utf16.count)
        guard field.isSettable(kAXSelectedTextRangeAttribute), field.setRange(range) == .done, field.readRange() == range else {
            return .failure(.unverified)
        }
        return .success(
            SelectedAll(pid: pid, field: field, matchesFocus: matchesFocus, range: range, valueHash: value.hashValue))
    }

    /// Whether the field, its text and the selection are as they were made.
    func holds(pid: pid_t, requested: (any AXInputNode)?) -> Bool {
        guard self.pid == pid, matchesFocus(requested), let value = field.readValue() else { return false }
        return value.utf16.count == range.length && value.hashValue == valueHash && field.readRange() == range
    }

    /// Whether the field still reads as it did when everything was selected.
    var unchanged: Bool { field.readValue().map { $0.hashValue } == valueHash }

    /// Replaces the selected text with `text` and checks the whole result,
    /// even when the old text already matched. Refocusing can collapse the
    /// selection, so the field, its text and the range must all be unchanged.
    func replace(with text: String, pid: pid_t, requested: (any AXInputNode)?, settle: TextSettle) -> Result<Bool, Failure> {
        guard holds(pid: pid, requested: requested) else { return .failure(.stale) }
        let expected = TextEntry.normalize(text)
        for attribute in [kAXSelectedTextAttribute, kAXValueAttribute] where field.isSettable(attribute) {
            switch field.set(attribute, text) {
            case .refused:
                continue
            case .ambiguous:
                return .failure(.unverified)
            case .done:
                if settle.wait(field, until: { TextEntry.normalize($0) == expected }) != nil {
                    return .success(attribute == kAXSelectedTextAttribute)
                }
                // Accepted, nothing changed (Chrome's page fields): the
                // whole value is next. Anything else is not written again.
                guard attribute == kAXSelectedTextAttribute, field.readValue().map({ $0.hashValue }) == valueHash else {
                    return .failure(.unverified)
                }
            }
        }
        return .failure(.unverified)
    }
}
