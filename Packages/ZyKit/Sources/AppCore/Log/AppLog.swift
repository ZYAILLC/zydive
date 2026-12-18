import Foundation

/// The app's local log, with one method per kind of thing it may record.
///
/// Every method takes only what may be logged: states, command kinds,
/// result and error codes, timings, model names and token usage. There is
/// no method that takes free text; where text matters, only its length is
/// recorded (`command(_:...)` logs the length of typed text).
public struct AppLog: Sendable {
    public let sink: any LogSink
    private let now: @Sendable () -> Date

    public init(sink: any LogSink, now: @escaping @Sendable () -> Date = { Date() }) {
        self.sink = sink
        self.now = now
    }

    /// A fixed event with checked fields. `kind` is an identifier such as
    /// `app_start`; string fields must be codes (`LogValue.code`).
    public func event(_ kind: String, _ fields: [String: LogValue] = [:]) async {
        await sink.write(LogEntry(time: now(), kind: kind, fields: fields))
    }

    /// The task moved to a new state.
    public func state(_ state: TaskState) async {
        await event("state", ["state": .code(state.rawValue)])
    }

    /// A command ran: its kind (and the length of any text it types), whether
    /// it worked, its failure code and how long it took.
    public func command(_ command: Command, ok: Bool, failure: FailureCode?, seconds: Double?) async {
        var fields = Self.fields(of: command)
        fields["ok"] = .bool(ok)
        if let failure { fields["failure"] = .code(failure.rawValue) }
        if let seconds { fields["ms"] = .ms(seconds) }
        await event("command", fields)
    }

    /// A model request finished: the model, token usage and timing.
    public func modelCall(_ model: ModelInfo, usage: TokenUsage?, seconds: Double?, error: String? = nil) async {
        var fields: [String: LogValue] = ["vendor": .code(model.vendor), "model": .code(model.model)]
        if let usage {
            fields["input_tokens"] = .int(usage.input)
            fields["output_tokens"] = .int(usage.output)
            fields["cached_tokens"] = .int(usage.cachedInput)
        }
        if let seconds { fields["ms"] = .ms(seconds) }
        if let error { fields["error"] = .code(error) }
        await event("model_call", fields)
    }

    /// An error by its code (an enum raw value, never a message).
    public func error(_ code: String, area: String) async {
        await event("error", ["code": .code(code), "area": .code(area)])
    }

    /// How the settings were found at start.
    public func settingsLoaded(_ report: SettingsStore.LoadReport) async {
        var fields: [String: LogValue] = [
            "source": .code(report.source.rawValue), "preserved": .int(report.preservedCount),
        ]
        if let v = report.storedVersion { fields["version"] = .int(v) }
        await event("settings_loaded", fields)
    }

    /// The loggable facts of a command: the verb, element numbers, and the
    /// length of any text. Never the text, keys, addresses or labels.
    public static func fields(of command: Command) -> [String: LogValue] {
        var fields: [String: LogValue] = ["verb": .code(command.verb)]
        switch command {
        case .type(let text):
            fields["length"] = .length(of: text)
        case .typeElement(let ref, let text):
            fields["element"] = .int(ref.number)
            fields["length"] = .length(of: text)
        case .pressElement(let ref), .focusElement(let ref), .pointElement(let ref, _):
            fields["element"] = .int(ref.number)
        case .press(let keys):
            fields["keys"] = .int(keys.count)
        default:
            break
        }
        return fields
    }
}

/// The task loop's log, written to the local log: one `command` entry per
/// command with its timings, and the loop's own events.
public struct EngineFileLog: EngineLog {
    public let log: AppLog

    public init(_ log: AppLog) {
        self.log = log
    }

    public func record(_ t: CommandTiming) async {
        var fields: [String: LogValue] = [
            "round": .int(t.round), "index": .int(t.index), "verb": .code(t.verb), "ok": .bool(t.ok),
            "plan_ms": .ms(t.lineDoneAt - t.requestAt), "wait_ms": .ms(t.userWait),
        ]
        if let f = t.failure { fields["failure"] = .code(f.rawValue) }
        if let d = t.decidedBy { fields["decided_by"] = .code(LogSafety.decisionSource(d)) }
        if let first = t.firstTokenAt { fields["first_token_ms"] = .ms(first - t.requestAt) }
        if let a = t.assessedAt { fields["assess_ms"] = .ms(a - t.lineDoneAt) }
        if let s = t.startedAt, let e = t.executedAt { fields["run_ms"] = .ms(e - s) }
        if let e = t.executedAt, let r = t.reactedAt { fields["react_ms"] = .ms(r - e) }
        await log.event("command", fields)
    }

    /// Loop events come with string fields; each is logged as a code, so
    /// anything that is not one (a sentence, a name) is written as `redacted`.
    public func event(_ kind: String, _ fields: [String: String]) async {
        await log.event(kind, fields.mapValues { LogValue.code($0) })
    }
}
