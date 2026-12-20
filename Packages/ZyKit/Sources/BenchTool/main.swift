// The bench tool: calibration, the acceptance tasks T1–T5 in FixtureApp and
// speed for one model, as a table and a results JSON file. Run it through
// scripts/bench.sh, which builds FixtureApp for live runs.
//
// Exit status: 0 every run passed; 1 some run failed; 2 bad command line or
// a model that cannot be used; 3 the tasks could not run here (for example
// live runs without ZY_LIVE_TESTS=1).
import AppCore
import Bench
import Foundation
import Providers

func fail(_ text: String, status: Int32) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(status)
}

let arguments = Array(CommandLine.arguments.dropFirst())
// The output language is needed before anything else can be said.
let outputLanguage: BenchLanguage = {
    if let i = arguments.firstIndex(of: "--lang"), i + 1 < arguments.count {
        return BenchLanguage(argument: arguments[i + 1]) ?? .english
    }
    return .english
}()
let text = BenchText(outputLanguage)

let options: BenchOptions
do {
    options = try BenchOptions.parse(arguments)
} catch {
    fail(text.format(error.key, error.args) + "\n\n" + text(.usage), status: 2)
}
if options.help {
    print(text(.usage))
    exit(0)
}

// ZY_SAVE_KEY_FOR=<vendor id>: reads an API key from standard input and
// keeps it in the keychain where the app keeps its keys, then exits. The key
// is never printed.
if let vendor = ProcessInfo.processInfo.environment["ZY_SAVE_KEY_FOR"] {
    do {
        try KeychainStore().save(try Secret(readLine() ?? ""), for: vendor)
        print(text(.keySaved, vendor))
        exit(0)
    } catch {
        fail(text(.keyNotSaved, vendor), status: 2)
    }
}

// Live conversations with a realtime model, instead of the tasks.
if let live = options.live {
    let catalog: VendorCatalog
    do {
        catalog = try VendorCatalog.bundled()
    } catch {
        fail(text(.errorModelUnavailable, live, "\(error)"), status: 2)
    }
    // Qwen's realtime models run on Alibaba Cloud; ZY_LIVE_ENDPOINT names
    // the workspace's own address, which the newer ones need.
    let qwen = live.hasPrefix("qwen")
    let endpoint = ProcessInfo.processInfo.environment["ZY_LIVE_ENDPOINT"]
    let liveVendor = qwen ? catalog["qwen-cn"]?.qwenRealtime(address: endpoint) : catalog["openai"]
    guard let base = liveVendor?.baseURL else { fail(text(.errorUnknownModel, live), status: 2) }
    let makeBackend: @Sendable (any ConsentChecking) -> (any LiveBackend)? = { consents in
        qwen
            ? RealtimeScenarios.qwen(model: live, endpoint: endpoint, catalog: catalog, consents: consents)
            : RealtimeScenarios.openAI(model: live, catalog: catalog, consents: consents)
    }
    if !options.consent {
        print(text(.liveConsentQuestion, base.description), terminator: " ")
        fflush(stdout)
        guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else {
            fail(text(.errorConsentRefused), status: 2)
        }
    }
    // The task model, when one is named, finds targets and checks the screen
    // for the live model, as in the app.
    var taskModel: VendorBenchModel?
    if case .vendor(let id, let name) = options.model {
        let addresses = VendorBenchModel.addresses(id, catalog: catalog)
        if let reason = VendorBenchModel.unavailable(id, catalog: catalog) {
            fail(text(.errorModelUnavailable, options.model.label, reason), status: 2)
        }
        if !options.consent {
            let shown = addresses.map(\.address.description).joined(separator: ", ")
            print(text(.consentQuestion, catalog[id]?.names.en ?? "ChatGPT", shown), terminator: " ")
            fflush(stdout)
            guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else {
                fail(text(.errorConsentRefused), status: 2)
            }
        }
        taskModel = VendorBenchModel(id: id, model: name, catalog: catalog, consents: RunConsent(addresses), fast: options.fast, imageDetail: options.detail)
    }
    let consents = RunConsent(vendor: qwen ? "qwen-cn" : "openai", address: base)
    // ZY_LIVE_CONNECT_ONLY=1 opens a session with the app's settings and
    // instructions and closes it: no audio, no screen, no window. It says
    // whether the vendor accepts the configuration.
    if ProcessInfo.processInfo.environment["ZY_LIVE_CONNECT_ONLY"] == "1" {
        guard let backend = makeBackend(consents) else {
            fail(text(.errorUnknownModel, live), status: 2)
        }
        do {
            try await backend.connect(instructions: LiveTools.instructions(spoken: false), tools: LiveTools.specs)
            await backend.close()
            print(text(.liveSessionAccepted))
            exit(0)
        } catch {
            print(text(.liveSessionRefused, "\(error)"))
            exit(1)
        }
    }
    let languages = options.languages
    // ZY_LIVE_SCENARIO=<name> holds that conversation only (while fixing one).
    let only = ProcessInfo.processInfo.environment["ZY_LIVE_SCENARIO"]
    let scenarios = languages.flatMap { RealtimeScenarios.all($0) }.filter { only == nil || $0.name == only }
    let result = await RealtimeScenarios.run(
        scenarios, backend: { makeBackend(consents) },
        taskModel: taskModel,
        progress: { FileHandle.standardError.write(Data("… \($0)\n".utf8)) })
    let records: [RealtimeConversation.Record]
    switch result {
    case .success(let r): records = r
    case .failure(let notRun):
        print(text(.liveNotRun, notRun.reason))
        exit(3)
    }
    print(text(.liveHeading, live))
    for r in records {
        let f = { (v: [Double]) in v.map { String(format: "%.1f", $0) }.joined(separator: "/") }
        print("\n\(r.name)  \(r.language.rawValue)  \(r.passed ? text(.livePassed) : text(.liveFailed))")
        print("  " + text(.liveTimes, f(r.firstStepAfterSpeech), f(r.firstWordsAfterSpeech), String(format: "%.0f", r.seconds), "\(r.tokens)"))
        print("  \(text(.liveHeard)): \(r.heard.joined(separator: " | "))")
        print("  \(text(.liveSaid)): \(r.modelSaid.joined(separator: " | "))")
        print("  \(text(.liveSteps)): \(r.steps.joined(separator: "; "))")
        for p in r.problems { print("  - \(p)") }
    }
    let path = options.out ?? "build/bench/live-\(live).json"
    do {
        let url = URL(filePath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(records).write(to: url, options: .atomic)
        print("\n" + text(.resultsWritten, path))
    } catch {
        fail(text(.errorWriteFailed, path, "\(error)"), status: 1)
    }
    exit(records.allSatisfy(\.passed) ? 0 : 1)
}

// The model.
let model: any BenchModel
switch options.model {
case .fake(let style):
    model = FakeModel(style: style)
case .vendor(let id, let name):
    let catalog: VendorCatalog
    do {
        catalog = try VendorCatalog.bundled()
    } catch {
        fail(text(.errorModelUnavailable, options.model.label, "\(error)"), status: 2)
    }
    if let reason = VendorBenchModel.unavailable(id, catalog: catalog) {
        fail(text(.errorModelUnavailable, options.model.label, reason), status: 2)
    }
    let addresses = VendorBenchModel.addresses(id, catalog: catalog)
    guard !addresses.isEmpty else {
        fail(text(.errorUnknownModel, options.model.label), status: 2)
    }
    if !options.consent {
        // The person at the terminal agrees, for this run only.
        let name = catalog[id]?.names.en ?? "ChatGPT"
        let shown = addresses.map(\.address.description).joined(separator: ", ")
        print(text(.consentQuestion, name, shown), terminator: " ")
        fflush(stdout)
        guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else {
            fail(text(.errorConsentRefused), status: 2)
        }
    }
    model = VendorBenchModel(id: id, model: name, catalog: catalog, consents: RunConsent(addresses), fast: options.fast, imageDetail: options.detail)
}

// Spoken requests: said by this Mac's voices, heard by the chosen recognizer.
var voice: SpokenRequests?
if let source = options.voice {
    let catalog: VendorCatalog
    do {
        catalog = try VendorCatalog.bundled()
    } catch {
        fail(text(.errorModelUnavailable, "--voice \(source.rawValue)", "\(error)"), status: 2)
    }
    if source == .openai, !options.consent {
        let address = SpokenRequests.openAIAddress(catalog)?.description ?? "OpenAI"
        print(text(.voiceConsentQuestion, address), terminator: " ")
        fflush(stdout)
        guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else {
            fail(text(.errorConsentRefused), status: 2)
        }
    }
    switch SpokenRequests.make(source, catalog: catalog) {
    case .success(let spoken): voice = spoken
    case .failure(let failure): fail(text(.errorModelUnavailable, "--voice \(source.rawValue)", "\(failure)"), status: 2)
    }
}

// The web tasks in a separate Chrome, instead of the tasks.
if options.web {
    guard let vendor = model as? VendorBenchModel else { fail(text(.errorUnknownModel, options.model.label), status: 2) }
    if let reason = WebBench.unavailableReason() {
        print(text(.liveNotRun, reason))
        exit(3)
    }
    let coordinates = vendor.info.coordinates
    let webJudge: (@Sendable (any SessionClock) -> (any Judge)?)? =
        if options.checks == "judge" { { vendor.judge(clock: $0) } } else { nil }
    // ZY_WEB_TASKS=W4,W5 runs those only (while fixing one).
    let only = ProcessInfo.processInfo.environment["ZY_WEB_TASKS"]?.split(separator: ",").map(String.init)
    let records: [WebRecord] = await WebBench.run(
        tasks: WebTask.all.filter { only?.contains($0.id) ?? true }, languages: options.languages, planner: { vendor.planner(coordinates: coordinates) },
        judge: webJudge, trustsDone: options.checks == "single",
        progress: { FileHandle.standardError.write(Data("… \($0)\n".utf8)) })
    print(text(.webHeading, options.model.label))
    for r in records {
        print("\n\(r.task) \(r.what)  \(r.language)  \(r.passed ? text(.livePassed) : text(.liveFailed))")
        if let why = r.notRun {
            print("  " + text(.liveNotRun, why))
            continue
        }
        print("  " + text(.webLine, String(format: "%.1f", r.seconds), "\(r.rounds)", "\(r.confirmations)", r.end, r.finalTitle))
        print("  \(text(.liveSteps)): \(r.commands.joined(separator: " "))")
        for step in r.steps { print("    \(step)") }
        if !r.told.isEmpty { print("  \(text(.webTold)): \(r.told.joined(separator: " | "))") }
    }
    let label = String(options.model.label.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
    let path = options.out ?? "build/bench/web-\(label).json"
    do {
        let url = URL(filePath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(records).write(to: url, options: .atomic)
        print("\n" + text(.resultsWritten, path))
    } catch {
        fail(text(.errorWriteFailed, path, "\(error)"), status: 1)
    }
    exit(records.allSatisfy(\.passed) ? 0 : 1)
}

let liveJudge: (@Sendable (any SessionClock) -> (any Judge)?)? =
    if options.checks == "judge", let vendor = model as? VendorBenchModel { { vendor.judge(clock: $0) } } else { nil }
let environment: any FixtureEnvironment =
    options.fixtureKind == .simulated
    ? SimEnvironment() : LiveEnvironment(judge: liveJudge, trustsDone: options.checks == "single")

let report = await BenchRunner.run(options, model: model, environment: environment, voice: voice) { step in
    FileHandle.standardError.write(Data("… \(step)\n".utf8))
}
print(ReportPrinter(outputLanguage).render(report))
if !ChatGPTPlanner.refusedModels.isEmpty {
    FileHandle.standardError.write(
        Data("… the ChatGPT plan route refused reasoning or image detail for: \(ChatGPTPlanner.refusedModels.sorted().joined(separator: ", "))\n".utf8))
}

// The results file.
let path: String = options.out ?? {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    let stamp = formatter.string(from: Date())
    let label = options.model.label.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }
    return "build/bench/\(stamp)-\(String(label)).json"
}()
do {
    let url = URL(filePath: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try report.json().write(to: url, options: .atomic)
    print("\n" + text(.resultsWritten, path))
} catch {
    fail(text(.errorWriteFailed, path, "\(error)"), status: 1)
}

if report.tasksSkipped != nil, !options.skip.contains(.tasks) { exit(3) }
exit(report.tasks.allSatisfy(\.verdict.passed) ? 0 : 1)
