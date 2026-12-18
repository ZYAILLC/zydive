import AppCore
import Testing

@Suite struct StepPhraseTests {
    func key(_ line: String) -> String { StepPhrase.text(forStepLine: line).key }

    @Test func actionsGetTheirTemplate() {
        #expect(key("click 340 200") == "island.step.click")
        #expect(key("press #4") == "island.step.click")
        #expect(key("double 10 10") == "island.step.click")
        #expect(key("type") == "island.step.type")
        #expect(key("type #3") == "island.step.type")
        #expect(key("scroll 100 200 0 3") == "island.step.scroll")
        #expect(key("wait 500") == "island.step.wait")
        #expect(key("drag 1 2 3 4") == "island.step.drag")
        #expect(key("focus #2") == "island.step.focus")
        let press = StepPhrase.text(forStepLine: "press cmd+shift+return")
        #expect(press == LocalizedText("island.step.press", ["⌘⇧Return"]))
        #expect(StepPhrase.text(forStepLine: "open \"Mail\"") == LocalizedText("island.step.open", ["Mail"]))
    }

    /// What is typed never reaches the island, whatever line the engine reports.
    @Test func typedTextIsNeverShown() {
        for line in ["type \"hunter2\"", "type #3 \"hunter2\"", "TYPE \"hunter2\""] {
            let t = StepPhrase.text(forStepLine: line)
            #expect(t == LocalizedText("island.step.type"), "\(line)")
            #expect(!t.args.joined().contains("hunter2"))
        }
        let secure = StepPhrase.text(.type, name: "Password", secure: true)
        #expect(secure == LocalizedText("island.step.typePassword"))
    }

    /// A model's sentence is never a step title.
    @Test func proseBecomesOtherAction() {
        #expect(key("Now I will send the money to Bob") == "island.step.other")
        #expect(key("") == "island.step.other")
        #expect(key("hold cmd") == "island.step.other")
        #expect(key("open") == "island.step.other")
    }

    /// Addresses are shown by host only: a link or a mail draft can carry
    /// a whole message.
    @Test func openShowsOnlyTheHostOfAnAddress() {
        #expect(
            StepPhrase.text(forStepLine: "open \"https://example.com/reset?token=abc\"")
                == LocalizedText("island.step.open", ["example.com"]))
        #expect(
            StepPhrase.text(forStepLine: "open \"mailto:bob@example.org?body=secret%20plan\"")
                == LocalizedText("island.step.open", ["example.org"]))
        #expect(
            StepPhrase.text(forStepLine: "open \"/Users/me/Documents/Plans\"")
                == LocalizedText("island.step.open", ["Plans"]))
    }

    @Test func namesAreOneShortLine() {
        let long = String(repeating: "a", count: 80)
        let t = StepPhrase.text(.click, name: "Re\nply \u{202E}\(long)")
        #expect(t.key == "island.step.clickNamed")
        let name = t.args[0]
        #expect(name.count == StepPhrase.maxName)
        #expect(name.hasPrefix("Re ply "))
        #expect(name.hasSuffix("…"))
    }
}

@Suite struct StepListTests {
    func list(_ updates: [StepUpdate]) -> StepList {
        var l = StepList()
        for u in updates { l.apply(u) }
        return l
    }

    @Test func anUpdateReplacesItsRow() {
        let l = list([
            StepUpdate(id: 1, text: "open \"Mail\"", status: .active),
            StepUpdate(id: 1, text: "open \"Mail\"", status: .done, durationMs: 800),
        ])
        #expect(l.rows.count == 1)
        #expect(l.rows[0].status == .done)
        #expect(l.rows[0].durationMs == 800)
    }

    /// Consecutive steps of the same kind are one row: three scrolls read
    /// as one "Scroll", with their time added up.
    @Test func consecutiveSameStepsMerge() {
        let l = list([
            StepUpdate(id: 1, text: "scroll 1 1 0 3", status: .done, durationMs: 100),
            StepUpdate(id: 2, text: "scroll 1 1 0 3", status: .done, durationMs: 150),
            StepUpdate(id: 3, text: "scroll 1 1 0 3", status: .active),
            StepUpdate(id: 4, text: "press #2", status: .pending),
        ])
        let rows = l.rows
        #expect(rows.count == 2)
        #expect(rows[0].title.key == "island.step.scroll")
        #expect(rows[0].count == 3)
        #expect(rows[0].status == .active)
        #expect(rows[0].durationMs == 250)
        #expect(rows[0].id == 1)
    }

    @Test func failedStepsAndPlannedStepsStayApart() {
        let l = list([
            StepUpdate(id: 1, text: "press #2", status: .failed),
            StepUpdate(id: 2, text: "press #3", status: .active),
            StepUpdate(id: 3, text: "wait 10", status: .pending),
            StepUpdate(id: 4, text: "wait 10", status: .pending),
        ])
        #expect(l.rows.map(\.status) == [.failed, .active, .pending, .pending])
    }

    /// Five rows around the current one; the rest are folded and counted.
    @Test func showsFiveAroundTheCurrentStep() {
        var updates: [StepUpdate] = []
        let verbs = ["click 1 1", "type", "wait 1", "scroll 1 1 0 1", "drag 1 1 2 2", "move 1 1", "copy 1 1 2 2"]
        for (i, v) in verbs.enumerated() {
            updates.append(StepUpdate(id: i, text: v, status: i < 4 ? .done : i == 4 ? .active : .pending))
        }
        let w = list(updates).window
        #expect(w.rows.count == 5)
        #expect(w.rows.map(\.id) == [2, 3, 4, 5, 6])
        #expect(w.hiddenBefore == 2)
        #expect(w.hiddenAfter == 0)

        let first = StepList.window(list(updates.enumerated().map { i, u in
            StepUpdate(id: u.id, text: u.text, status: i == 0 ? .active : .pending)
        }).rows)
        #expect(first.rows.map(\.id) == [0, 1, 2, 3, 4])
        #expect(first.hiddenBefore == 0)
        #expect(first.hiddenAfter == 2)

        let middle = StepList.window(list(updates.enumerated().map { i, u in
            StepUpdate(id: u.id, text: u.text, status: i < 3 ? .done : i == 3 ? .confirming : .pending)
        }).rows)
        #expect(middle.rows.map(\.id) == [1, 2, 3, 4, 5])
        #expect(middle.hiddenBefore == 1 && middle.hiddenAfter == 1)
    }

    @Test func progressCountsRows() {
        let l = list([
            StepUpdate(id: 1, text: "open \"Mail\"", status: .done),
            StepUpdate(id: 2, text: "type", status: .active),
            StepUpdate(id: 3, text: "press cmd+return", status: .pending),
            StepUpdate(id: 4, text: "open \"Calendar\"", status: .pending),
        ])
        #expect(l.progress?.current == 2)
        #expect(l.progress?.total == 4)
        #expect(StepList().progress == nil)
    }
}
