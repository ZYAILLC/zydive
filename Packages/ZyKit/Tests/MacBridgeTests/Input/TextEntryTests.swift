// Portions derived from Freefall (MIT). See NOTICE.
import ApplicationServices
import CoreGraphics
import Foundation
import Testing

@testable import AppCore
@testable import MacBridge

/// Typing through accessibility, with fake attributes: no app is opened.
/// The rule under test: a write that cannot be confirmed is never followed
/// by another write or by keys, so text is never typed twice.
@Suite struct TextEntryTests {
    final class Field {
        var value = ""
        var range = NSRange(location: 0, length: 0)
        var focused = true
        var writes: [String] = []
        var reads = 0
        var settable: Set<String> = [kAXSelectedTextAttribute, kAXValueAttribute, kAXSelectedTextRangeAttribute]
        /// What a write reports, and whether it changes anything.
        var outcome: AXOutcome = .done
        var applies = true
        /// Attributes whose writes are accepted and change nothing.
        var ignores: Set<String> = []

        init(_ value: String = "") {
            self.value = value
            range = NSRange(location: value.utf16.count, length: 0)
        }

        func field(secure: Bool = false) -> AXTextField {
            var f = AXTextField(
                isSecure: secure,
                readValue: {
                    self.reads += 1
                    return self.value
                },
                isSettable: { self.settable.contains($0) },
                set: { attribute, text in
                    self.writes.append(attribute)
                    guard self.outcome == .done || self.outcome == .ambiguous, self.applies, !self.ignores.contains(attribute)
                    else { return self.outcome }
                    self.value =
                        attribute == kAXValueAttribute ? text : (self.value as NSString).replacingCharacters(in: self.range, with: text)
                    self.range = NSRange(location: self.value.utf16.count, length: 0)
                    return self.outcome
                })
            f.readRange = { self.range }
            f.setRange = {
                self.range = $0
                return .done
            }
            return f
        }
    }

    let quick = TextSettle(timeout: 0, sleep: { _ in })

    @Test func selectedTextIsWrittenOnceAndReadBack() {
        let input = Field("名字：")
        #expect(TextEntry.insert("张伟", into: input.field(), settle: quick) == .verified(selected: true))
        #expect(input.value == "名字：张伟" && input.writes == [kAXSelectedTextAttribute])
    }

    @Test func theWholeValueIsSetWhenTheSelectionIsNotWritable() {
        let input = Field("abc")
        input.settable.remove(kAXSelectedTextAttribute)
        #expect(TextEntry.insert("abc", into: input.field(), settle: quick) == .verified(selected: false))
        // Already containing the text: the count has to go up.
        #expect(input.value == "abcabc" && input.writes == [kAXValueAttribute])
    }

    @Test func anAcceptedWriteThatDoesNotShowIsNeverRetried() {
        let input = Field("x")
        input.applies = false
        #expect(TextEntry.insert("hello", into: input.field(), settle: quick) == .unverified)
        // Both writes changed nothing; the caller types no keys.
        #expect(input.writes == [kAXSelectedTextAttribute, kAXValueAttribute] && input.value == "x")
    }

    /// Chrome's page fields: the selected-text write answers "done" and
    /// changes nothing; the whole value is written next.
    @Test func anIgnoredSelectedTextWriteIsFollowedByTheWholeValue() throws {
        let input = Field("x")
        input.ignores = [kAXSelectedTextAttribute]
        #expect(TextEntry.insert("hello", into: input.field(), settle: quick) == .verified(selected: false))
        #expect(input.writes == [kAXSelectedTextAttribute, kAXValueAttribute] && input.value == "xhello")

        let replaced = Field("海棠")
        let selection = try SelectedAll.make(field: replaced.field(), pid: 42, matchesFocus: { _ in true }).get()
        replaced.ignores = [kAXSelectedTextAttribute]
        #expect(try selection.replace(with: "新月", pid: 42, requested: nil, settle: quick).get() == false)
        #expect(replaced.value == "新月")
    }

    /// A first write that left something unexpected is never followed by another.
    @Test func aWriteThatLeftOtherTextIsNeverRetried() {
        let input = Field("x")
        var f = input.field()
        let set = f.set
        f.set = { attribute, _ in set(attribute, "?") }
        #expect(TextEntry.insert("hello", into: f, settle: quick) == .unverified)
        #expect(input.writes == [kAXSelectedTextAttribute] && input.value == "x?")
    }

    @Test func aWriteWithoutAnswerIsNeverRetried() {
        let input = Field()
        input.outcome = .ambiguous
        input.applies = false
        #expect(TextEntry.insert("hello", into: input.field(), settle: quick) == .unverified)
        #expect(input.writes == [kAXSelectedTextAttribute])
    }

    @Test func refusedWritesFallThroughToKeys() {
        let input = Field("v")
        input.outcome = .refused
        #expect(TextEntry.insert("hello", into: input.field(), settle: quick) == .notPossible)
        #expect(input.writes == [kAXSelectedTextAttribute, kAXValueAttribute] && input.value == "v")
        let readOnly = Field("v")
        readOnly.settable = []
        #expect(TextEntry.insert("hello", into: readOnly.field(), settle: quick) == .notPossible)
        #expect(readOnly.writes.isEmpty)
    }

    @Test func aSlowFieldIsWaitedForWithinTheWindow() {
        let input = Field()
        input.applies = false
        var polls = 0
        let field = input.field()
        let settle = TextSettle(timeout: 0.2) { _ in
            polls += 1
            if polls == 5 { input.value = "late" }  // shows up after 50 ms
        }
        #expect(TextEntry.insert("late", into: field, settle: settle) == .verified(selected: true))
        #expect(polls == 5)
    }

    @Test func aPasswordFieldIsNeverRead() {
        let input = Field()
        #expect(TextEntry.insert("secret", into: input.field(secure: true), settle: quick) == .verified(selected: true))
        #expect(input.reads == 0)
        #expect(
            SelectedAll.make(field: input.field(secure: true), pid: 42, matchesFocus: { _ in true }).failureValue == .stale)
        #expect(input.reads == 0)
    }

    @Test func chromiumEmptyValueSentinelIsDropped() {
        let input = Field("\n")
        input.settable.remove(kAXSelectedTextAttribute)
        #expect(TextEntry.insert("hi", into: input.field(), settle: quick) == .verified(selected: false))
        #expect(input.value == "hi")
    }

    // MARK: select all, then replace

    @Test func replacingIdenticalTextNeverAppends() throws {
        let input = Field("松竹🍎")
        for text in ["海棠", "海棠"] {
            let selection = try SelectedAll.make(field: input.field(), pid: 42, matchesFocus: { _ in input.focused }).get()
            #expect(input.range == NSRange(location: 0, length: input.value.utf16.count))
            #expect((try? selection.replace(with: text, pid: 42, requested: nil, settle: quick).get()) == true)
            #expect(input.value == text)
        }
        #expect(input.writes == [kAXSelectedTextAttribute, kAXSelectedTextAttribute])
    }

    @Test func changedProcessFocusValueOrRangeRefusesTheWrite() throws {
        for change in ["pid", "focus", "value", "range"] {
            let input = Field("海棠")
            let selection = try SelectedAll.make(field: input.field(), pid: 42, matchesFocus: { _ in input.focused }).get()
            if change == "focus" { input.focused = false }
            if change == "value" { input.value = "海风" }  // same length
            if change == "range" { input.range = NSRange(location: 2, length: 0) }
            let result = selection.replace(with: "新月", pid: change == "pid" ? 41 : 42, requested: nil, settle: quick)
            #expect(result.failureValue == .stale)
            #expect(input.writes.isEmpty)
        }
    }

    @Test func anIgnoredSelectionOrReplacementIsReportedNotRetried() throws {
        let input = Field("海棠")
        var f = input.field()
        f.setRange = { _ in .done }  // claims success, selects nothing
        #expect(SelectedAll.make(field: f, pid: 42, matchesFocus: { _ in true }).failureValue == .unverified)
        let selection = try SelectedAll.make(field: input.field(), pid: 42, matchesFocus: { _ in true }).get()
        input.applies = false
        #expect(selection.replace(with: "新月", pid: 42, requested: nil, settle: quick).failureValue == .unverified)
        #expect(input.writes.count == 2 && input.value == "海棠")
    }

    @Test func insertCheckToleratesEditorNormalization() {
        #expect(TextEntry.didInsert("a b", before: "\n", after: "a\u{00A0}b\n", requireCountIncrease: false))
        #expect(!TextEntry.didInsert("ab", before: "ab", after: "ab", requireCountIncrease: true))
        #expect(TextEntry.didInsert("ab", before: "ab", after: "abab", requireCountIncrease: true))
        #expect(!TextEntry.didInsert("ab", before: "x", after: "y", requireCountIncrease: false))
    }
}

extension Result {
    var failureValue: Failure? {
        if case .failure(let f) = self { return f }
        return nil
    }
}

@Suite struct InputPartsTests {
    @Test func keyboardLayoutResolvesCharactersByLayoutAndNamedKeysByCode() {
        // An AZERTY-like probe: code 12 types "a", code 0 types "q".
        let table = KeyboardLayout.buildTable { code, mod in
            switch (code, mod) {
            case (12, 0): "a"
            case (0, 0): "q"
            case (24, 0): "="
            case (24, 2): "+"  // shift layer
            case (81, 0): "="  // keypad equals must not shadow the main key
            default: nil
            }
        }
        #expect(table["a"] == KeyStroke(code: 12))
        #expect(table["+"] == KeyStroke(code: 24, flags: Keys.flags(for: ["shift"])))
        #expect(table["="] == KeyStroke(code: 24))
        let layout = KeyboardLayout(table: table)
        #expect(layout.resolve("a")?.code == 12)
        #expect(layout.resolve("return")?.code == 36)
        // A character this layout cannot type keeps its ANSI position.
        #expect(layout.resolve("z")?.code == Keys.code("z"))
        #expect(layout.resolve("nonsense") == nil)
    }

    @Test func everyEventCarriesTheTag() throws {
        let poster = CGEventPoster(
            stop: InputStopSignal(), layout: KeyboardLayout(table: [:]),
            windows: { [WindowInfo(id: 1, ownerPID: 999_001, bounds: CGRect(x: 0, y: 0, width: 400, height: 300))] })
        let samples: [(OSEvent, PostTarget)] = [
            (OSEvent(.keyDown, key: "a"), .system), (OSEvent(.unicode, text: "你好"), .process(999_001)),
            (OSEvent(.mouseDown, x: 10, y: 10), .system), (OSEvent(.mouseDown, x: 10, y: 10), .process(999_001)),
            (OSEvent(.scroll, x: 10, y: 10, dy: -3), .system), (OSEvent(.scroll, x: 10, y: 10, dy: -3), .process(999_001)),
        ]
        for (e, target) in samples {
            let events = try poster.events(for: e, to: target)
            #expect(!events.isEmpty)
            for ev in events { #expect(InjectedInput.isOurs(ev)) }
        }
        let unicode = try poster.events(for: OSEvent(.unicode, text: "你好"), to: .process(999_001))
        #expect(unicode.count == 2 && unicode.map { $0.type } == [.keyDown, .keyUp])
        #expect(unicode.allSatisfy { $0.getIntegerValueField(.keyboardEventKeycode) == 0 })
        // Scroll to a process: the window is set and the lines are kept.
        let scroll = try #require(try poster.events(for: OSEvent(.scroll, x: 10, y: 10, dy: -3), to: .process(999_001)).first)
        #expect(scroll.type == .scrollWheel && scroll.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -3)
        // A process with no window cannot take pointer events.
        #expect(throws: PostError.noWindow) { try poster.events(for: OSEvent(.mouseDown, x: 1, y: 1), to: .process(4)) }
    }

    @Test func injectedInputCountsAsOursUntilTheGraceEnds() {
        final class Now: @unchecked Sendable { var value = 10.0 }
        let now = Now()
        let injected = InjectedInput(clock: { now.value })
        #expect(!injected.posting)
        injected.begin()
        #expect(injected.posting)
        injected.end()
        now.value += 0.2
        #expect(injected.posting)
        now.value += 0.2
        #expect(!injected.posting)
    }

    @Test func stopSignalHoldsUntilReset() {
        let stop = InputStopSignal()
        #expect(!stop.isStopped)
        stop.stop()
        stop.stop()
        #expect(stop.isStopped)
        stop.reset()
        #expect(!stop.isStopped)
    }
}
