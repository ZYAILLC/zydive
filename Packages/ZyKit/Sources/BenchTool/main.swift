// The bench tool: calibration, the acceptance tasks T1–T5 in FixtureApp and
// speed for one model, as a table and a results JSON file. Run it through
// scripts/bench.sh, which builds FixtureApp for live runs.
//
// Exit status: 0 every run passed; 1 some run failed; 2 bad command line or
// a model that cannot be used; 3 the tasks could not run here (for example
// live runs without ZY_LIVE_TESTS=1).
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
    model = VendorBenchModel(id: id, model: name, catalog: catalog, consents: RunConsent(addresses), fast: options.fast)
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

let environment: any FixtureEnvironment =
    options.fixtureKind == .simulated ? SimEnvironment() : LiveEnvironment()

let report = await BenchRunner.run(options, model: model, environment: environment, voice: voice) { step in
    FileHandle.standardError.write(Data("… \(step)\n".utf8))
}
print(ReportPrinter(outputLanguage).render(report))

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
