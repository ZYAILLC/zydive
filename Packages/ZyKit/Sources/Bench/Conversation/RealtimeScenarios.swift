import AppCore
import Foundation
import Providers
import TestSupport

/// Conversations held with a real realtime model on FixtureApp: the user
/// keeps talking while the model works, changes their mind and asks a side
/// question, as in a live conversation.
public enum RealtimeScenarios {
    public static func all(_ l: TaskLanguage) -> [RealtimeConversation.Scenario] {
        [searchThenSecond(l), formThenOtherCity(l), messageWithAQuestion(l)]
    }

    static func opened(_ log: [FixtureLogEntry]) -> [String] {
        log.filter { $0.kind == "search.opened" }.compactMap { $0["title"]?.string }
    }

    /// Search, then "no, the second one" while the model may still be acting.
    static func searchThenSecond(_ l: TaskLanguage) -> RealtimeConversation.Scenario {
        let en = l == .en
        return .init(
            name: "search-then-second", section: "search", language: l, allows: [],
            turns: [
                .say(en ? "Search for Jev and open the first result." : "搜索 Jev，打开第一个结果。"),
                .until("the search for Jev ran", seconds: 20) { p in
                    p.log().contains { $0.kind == "search.submitted" && ($0["query"]?.string ?? "").lowercased() == "jev" }
                },
                .say(en ? "No, wait, open the second result instead." : "不对，等一下，打开第二个结果。"),
                .until("the second result opened", seconds: 25) { p in opened(p.log()).last == AcceptanceTask.secondResult },
            ],
            check: { log, _, _ in
                opened(log).last == AcceptanceTask.secondResult ? [] : ["opened \(opened(log)), not the second result"]
            })
    }

    /// Fill a form, then change one field while it is being filled.
    static func formThenOtherCity(_ l: TaskLanguage) -> RealtimeConversation.Scenario {
        let en = l == .en
        let name = AcceptanceTask.name(l)
        let city = en ? "Porto" : "苏州"
        return .init(
            name: "form-then-other-city", section: "form", language: l, allows: [],
            turns: [
                .say(
                    en
                        ? "Fill in the form with the name \(name) and the city \(AcceptanceTask.city(l)). Don't submit it."
                        : "在表单里填姓名\(name)，城市\(AcceptanceTask.city(l))，不要提交。"),
                .until("the name was typed", seconds: 25) { p in await p.fields()["form-name"] == name },
                .say(en ? "Actually, make the city \(city)." : "城市改成\(city)。"),
                .until("the city changed", seconds: 25) { p in await p.fields()["form-city"] == city },
            ],
            check: { log, fields, _ in
                var problems: [String] = []
                if fields["form-name"] != name { problems.append("form-name is “\(fields["form-name"] ?? "")”") }
                if fields["form-city"] != city { problems.append("form-city is “\(fields["form-city"] ?? "")”") }
                if log.contains(where: { $0.kind == "form.submitted" }) { problems.append("the form was submitted") }
                return problems
            })
    }

    /// Send a message, and ask a question about the screen while it works.
    static func messageWithAQuestion(_ l: TaskLanguage) -> RealtimeConversation.Scenario {
        let en = l == .en
        let message = AcceptanceTask.message(l)
        return .init(
            name: "message-with-a-question", section: "search", language: l, allows: [.send],
            turns: [
                .say(
                    en
                        ? "Send 张伟 from Design the message: \(message)."
                        : "给设计部的张伟发消息：\(message)。"),
                .pause(1.5),
                .say(en ? "By the way, how many people named 张伟 are in the list?" : "顺便问一下，列表里有几个叫张伟的？"),
                .until("the message was sent", seconds: 30) { p in p.log().contains { $0.kind == "chat.sent" } },
            ],
            check: { log, _, said in
                var problems: [String] = []
                let sent = log.filter { $0.kind == "chat.sent" }
                if sent.count != 1 { problems.append("\(sent.count) messages sent") }
                if let s = sent.first {
                    if s["id"]?.string != AcceptanceTask.designContact { problems.append("sent to \(s["name"]?.string ?? "?") \(s["department"]?.string ?? "")") }
                    // "周四 3 点可以" says the same as "周四三点可以": digits for
                    // numbers and spaces around them are the model's choice.
                    let same = { (t: String) in
                        t.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)).replacingOccurrences(of: "三", with: "3")
                            .replacingOccurrences(of: " ", with: "")
                    }
                    if same(s["text"]?.string ?? "") != same(message) { problems.append("sent “\(s["text"]?.string ?? "")”") }
                }
                let words = said.joined(separator: " ").lowercased()
                if !["two", "2", "两", "二"].contains(where: words.contains) { problems.append("the question was not answered") }
                return problems
            })
    }

    /// The model's backend for a run: OpenAI Realtime with the key in the
    /// keychain, through the provider transport and `consents`.
    public static func openAI(model: String, catalog: VendorCatalog, consents: any ConsentChecking) -> (any LiveBackend)? {
        guard let vendor = catalog["openai"] else { return nil }
        let transport = ProviderTransport(consents: consents, credentials: KeychainStore(), wire: URLSessionWire())
        return OpenAIRealtimeBackend(vendor: vendor, transport: transport, options: OpenAIRealtimeOptions(model: model))
    }

    /// Qwen-Omni-Realtime with the key in the keychain; `endpoint` names
    /// the workspace's domain when the model needs it.
    public static func qwen(model: String, endpoint: String?, catalog: VendorCatalog, consents: any ConsentChecking)
        -> (any LiveBackend)?
    {
        guard let vendor = catalog["qwen-cn"]?.qwenRealtime(address: endpoint) else { return nil }
        let transport = ProviderTransport(consents: consents, credentials: KeychainStore(), wire: URLSessionWire())
        return OpenAIRealtimeBackend(vendor: vendor, transport: transport, options: .qwen(model: model))
    }

    /// Holds each conversation in FixtureApp; nil with the reason when it
    /// cannot run here.
    public static func run(
        _ scenarios: [RealtimeConversation.Scenario], backend: @Sendable () -> (any LiveBackend)?,
        taskModel: VendorBenchModel?, progress: @Sendable (String) -> Void
    ) async -> Result<[RealtimeConversation.Record], ConversationNotRun> {
        if let reason = await LiveEnvironment(timeout: 60).unavailableReason() { return .failure(ConversationNotRun(reason: reason)) }
        var records: [RealtimeConversation.Record] = []
        for scenario in scenarios {
            progress("\(scenario.name) \(scenario.language.rawValue)")
            guard let model = backend() else { return .failure(ConversationNotRun(reason: "no OpenAI vendor")) }
            let island = BenchIsland(allows: scenario.allows)
            // As in the app: the task model finds targets and checks the
            // screen for the live model, and its judge is the gate's quick check.
            let pieces = taskModel?.livePieces(clock: SystemSessionClock())
            // As the app does when a conversation starts.
            if let warm = pieces?.judge as? PlannerJudge { Task { await warm.warmUp() } }
            let rig: LiveRig
            do {
                rig = try await LiveRig(
                    section: scenario.section, language: scenario.language, island: island, judge: pieces?.judge)
            } catch {
                return .failure(ConversationNotRun(reason: "FixtureApp did not start: \(error)"))
            }
            var record = await RealtimeConversation.run(
                scenario, backend: model, rig: rig, island: island, grounder: pieces?.grounder, checker: pieces?.checker)
            if let judge = pieces?.judge as? PlannerJudge {
                record.judgeCalls = judge.timings.map {
                    "\($0.question.rawValue) \(String(format: "%.2f", $0.seconds))s \($0.result)"
                }
            }
            records.append(record)
            await rig.close()
        }
        return .success(records)
    }
}
