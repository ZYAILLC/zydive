import AppCore
import ApplicationServices
import Foundation
import TestSupport

/// T1 and T3 as live conversations, in English and Chinese, each with the
/// user changing their mind halfway:
///
/// - T1: the user asks for the first result; while the model's batch is
///   still running (the search went out, the click on the first result has
///   not), they cut in: the second one. The model's voice stops, the vendor
///   withdraws the batch, and the model opens the second result instead.
/// - T3: the user names 张伟 in Sales; once the model chose that contact,
///   they cut in: the one in Design. The model chooses the other 张伟,
///   types the message and presses Return, which asks first.
///
/// The realtime model never writes coordinates: every target is a
/// description the app finds on the screen itself.
public enum LiveTaskScripts {
    static func act(_ lines: [String]) -> JSONValue { .object(["lines": .array(lines.map(JSONValue.string))]) }
    static func say(_ text: String) -> JSONValue { .object(["text": .string(text)]) }

    /// The script for `task` in `language`; `log` reads FixtureApp's action log.
    public static func script(
        _ task: TaskID, _ language: TaskLanguage, log: @escaping @Sendable () -> [FixtureLogEntry]
    ) -> [LiveScriptStep]? {
        switch task {
        case .t1: searchAndChangeOfMind(language, log: log)
        case .t3: messageAndChangeOfMind(language, log: log)
        default: nil
        }
    }

    /// The first call of T1: search, wait a moment, then open the first result.
    public static let firstBatch = "call-first"

    static func searchAndChangeOfMind(_ l: TaskLanguage, log: @escaping @Sendable () -> [FixtureLogEntry]) -> [LiveScriptStep] {
        let en = l == .en
        let searched: @Sendable () async -> Bool = {
            log().contains { $0.kind == "search.submitted" && ($0["query"]?.string ?? "").lowercased() == "jev" }
        }
        return [
            .user(
                partials: en ? ["Search for Jev", "Search for Jev and open the first"] : ["搜索 Jev", "搜索 Jev，打开第一个"],
                final: en ? "Search for Jev and open the first result" : "搜索 Jev，打开第一个结果"),
            .model(en ? "Searching for Jev, then opening the first result." : "好，搜索 Jev，然后打开第一个结果。", voice: 3),
            .call(
                id: firstBatch, tool: LiveTools.act,
                arguments: act(
                    en
                        ? [#"type @"search field" "Jev""#, #"click @"Search button""#, "wait 2000", #"click @"first result""#]
                        : [#"type @"搜索框" "Jev""#, #"click @"搜索按钮""#, "wait 2000", #"click @"第一个结果""#]),
                wait: false),
            // The search went out; the batch now waits before its click.
            .until("the search for Jev ran", searched),
            .bargeIn(partial: en ? "No, wait" : "不对，等一下", withdraw: [firstBatch]),
            .user(partials: [], final: en ? "No, wait, open the second one" : "不对，等一下，打开第二个"),
            .model(en ? "Opening the second result." : "好，打开第二个结果。", voice: 2),
            .call(
                id: "call-second", tool: LiveTools.act,
                arguments: act([en ? #"click @"second result""# : #"click @"第二个结果""#]), wait: true),
            .call(
                id: "call-say", tool: LiveTools.say,
                arguments: say(en ? "Opened the second result." : "已打开第二个结果。"), wait: true),
            .turnComplete,
        ]
    }

    static func messageAndChangeOfMind(_ l: TaskLanguage, log: @escaping @Sendable () -> [FixtureLogEntry]) -> [LiveScriptStep] {
        let en = l == .en
        let message = AcceptanceTask.message(l)
        return [
            .user(
                partials: en ? ["Send 张伟", "Send 张伟 from Sales"] : ["给张伟", "给张伟（销售）"],
                final: en ? "Send 张伟 from Sales the message “\(message)”" : "给张伟（销售）发一句“\(message)”"),
            .model(en ? "Choosing 张伟 in Sales." : "好，先选销售的张伟。", voice: 2),
            .call(
                id: "call-sales", tool: LiveTools.act,
                arguments: act([en ? #"click @"张伟 · Sales""# : #"click @"张伟 · 销售""#]), wait: true),
            .model(en ? "Now the message." : "现在写消息。", voice: 2),
            .bargeIn(partial: en ? "No, not Sales" : "不对，不是销售", withdraw: []),
            .user(partials: [], final: en ? "No, not Sales, 张伟 in Design" : "不对，不是销售，是设计的张伟"),
            .model(en ? "Got it, 张伟 in Design." : "明白，改成设计的张伟。", voice: 2),
            .call(
                id: "call-design", tool: LiveTools.act,
                arguments: act(
                    en
                        ? [#"click @"张伟 · Design""#, "type @\"Message\" \"\(message)\"", "press return"]
                        : [#"click @"张伟 · 设计""#, "type @\"消息\" \"\(message)\"", "press return"]),
                wait: true),
            .call(
                id: "call-say", tool: LiveTools.say,
                arguments: say(en ? "Sent to 张伟 in Design." : "已发给设计的张伟。"), wait: true),
            .turnComplete,
        ]
    }
}

extension SimEnvironment.Rig {
    /// The simulated FixtureApp as the ground for a live conversation.
    func conversation(island: BenchIsland) -> LiveConversationRig {
        let fixture = self.fixture
        return LiveConversationRig(
            clock: clock, screen: screen, frames: frames, feed: feed, probe: probe, gate: gate, runner: runner,
            island: island, log: { fixture.entries }, fields: { fixture.fields })
    }
}

extension SimEnvironment {
    /// T1 or T3 as a scripted live conversation on the simulated FixtureApp.
    /// `allows` replaces the task's own (to have a send refused).
    public func runConversation(
        _ id: TaskID, _ language: TaskLanguage, allows: Set<RiskKind>? = nil, mode: RunMode = .background
    ) async -> LiveConversationRecord? {
        let task = AcceptanceTask.task(id)
        let island = BenchIsland(allows: allows ?? task.allows)
        let rig = await Rig(section: task.section, language: language, island: island, limits: limits)
        let fixture = rig.fixture
        guard let script = LiveTaskScripts.script(id, language, log: { fixture.entries }) else { return nil }
        let record = await LiveConversationRun.run(
            script, task: task, language: language, rig: rig.conversation(island: island), mode: mode)
        await rig.frames.detach()
        await rig.screen.stop()
        return record
    }
}

extension LiveEnvironment {
    /// T1 or T3 as a scripted live conversation on the real FixtureApp: its
    /// capture (FixtureApp only, password mask on), element reader, target
    /// probe and background input. Nil with the reason when it cannot run
    /// here (live tests off, a permission missing, the screen locked).
    public func runConversation(_ id: TaskID, _ language: TaskLanguage) async -> Result<LiveConversationRecord, ConversationNotRun> {
        if let reason = await unavailableReason() { return .failure(ConversationNotRun(reason: reason)) }
        let task = AcceptanceTask.task(id)
        let island = BenchIsland(allows: task.allows)
        let rig: LiveRig
        do {
            rig = try await LiveRig(section: task.section, language: language, island: island)
        } catch {
            return .failure(ConversationNotRun(reason: "FixtureApp did not start: \(error)"))
        }
        let fixture = rig.fixture
        let ax = rig.ax
        guard let script = LiveTaskScripts.script(id, language, log: { fixture.entries() }) else {
            await rig.close()
            return .failure(ConversationNotRun(reason: "no live script for \(id.rawValue)"))
        }
        let ground = LiveConversationRig(
            clock: rig.clock, screen: rig.pump, frames: rig.frames, feed: rig.feed, probe: rig.probe, gate: rig.gate,
            runner: rig.runner, island: island, log: { fixture.entries() },
            fields: {
                // Values set through accessibility do not always reach the log.
                var fields: [String: String] = [:]
                for id in ["form-name", "form-city", "chat-input", "search-field"] {
                    if let e = ax.element(id), let v = ax.string(e, kAXValueAttribute as String) { fields[id] = v }
                }
                return fields
            })
        let record = await LiveConversationRun.run(script, task: task, language: language, rig: ground)
        await rig.close()
        return .success(record)
    }
}

/// Why a live conversation on the real FixtureApp did not run.
public struct ConversationNotRun: Error, Sendable {
    public let reason: String
}
