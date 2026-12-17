import Foundation

public enum Prompts {
    /// Short system prompt: one command line in the ZyDive command format.
    public static let benchInstructions = """
    You operate a Mac for the user by writing command lines. The image is a screenshot; \
    coordinates are screenshot pixels with the origin at the top-left corner.
    Commands: click X Y | double X Y | type "text" | press KEY | done "summary"
    Reply with exactly one command line for the next action and nothing else: no explanation, no code fence.
    """

    public static func benchTask(_ label: String, _ w: Int, _ h: Int) -> String {
        "Task: click the \"\(label)\" button.\nScreenshot: \(w)x\(h) pixels."
    }
}

public struct BenchRun: Codable, Sendable {
    public var run: Int
    public var target: String
    public var timing: StreamTiming
    public var hit: Bool?

    public init(run: Int, target: String, timing: StreamTiming, hit: Bool?) {
        self.run = run; self.target = target; self.timing = timing; self.hit = hit
    }
}

public struct BenchReport: Codable, Sendable {
    public var kind = "bench"
    public var date: Date
    public var apiBase: String
    public var model: String
    public var effort: String?
    public var detail: String?
    public var imageBytes: Int
    public var imageSize: String
    public var runs: [BenchRun]
    public var okRuns: Int
    public var hits: Int
    public var medianFirstCommand: Double?
    public var maxFirstCommand: Double?
    public var medianFirstByte: Double?
    public var medianFirstDelta: Double?
    public var medianCompleted: Double?
    public var errors: [String]
    public var renderAndEncodeSeconds: Double
    public var comparison = "freefall via Codex app-server: 3.4-7.3 s to first command (5 runs)"

    public init(date: Date, apiBase: String, model: String, effort: String?, detail: String?, imageBytes: Int,
                imageSize: String, runs: [BenchRun], okRuns: Int, hits: Int, medianFirstCommand: Double?,
                maxFirstCommand: Double?, medianFirstByte: Double?, medianFirstDelta: Double?,
                medianCompleted: Double?, errors: [String], renderAndEncodeSeconds: Double) {
        self.date = date; self.apiBase = apiBase; self.model = model; self.effort = effort; self.detail = detail
        self.imageBytes = imageBytes; self.imageSize = imageSize; self.runs = runs; self.okRuns = okRuns
        self.hits = hits; self.medianFirstCommand = medianFirstCommand; self.maxFirstCommand = maxFirstCommand
        self.medianFirstByte = medianFirstByte; self.medianFirstDelta = medianFirstDelta
        self.medianCompleted = medianCompleted; self.errors = errors
        self.renderAndEncodeSeconds = renderAndEncodeSeconds
    }
}

public func median(_ xs: [Double]) -> Double? {
    guard !xs.isEmpty else { return nil }
    let s = xs.sorted()
    return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
}

public struct ProbeResult: Codable, Sendable {
    public var variant: String
    public var accepted: Bool
    public var error: String?
    public var param: String?
    public var httpStatus: Int?
    public var seconds: Double?

    public init(variant: String, accepted: Bool, error: String?, param: String?, httpStatus: Int?, seconds: Double?) {
        self.variant = variant; self.accepted = accepted; self.error = error; self.param = param
        self.httpStatus = httpStatus; self.seconds = seconds
    }
}

public struct ProbeReport: Codable, Sendable {
    public var kind = "probe-params"
    public var date: Date
    public var apiBase: String
    public var model: String
    public var results: [ProbeResult]

    public init(date: Date, apiBase: String, model: String, results: [ProbeResult]) {
        self.date = date; self.apiBase = apiBase; self.model = model; self.results = results
    }
}

public enum ParamProbe {
    /// Variants: one baseline, the optional parameters under test, and two
    /// negative controls the docs say are rejected (to prove rejections show).
    public static func variants(model: String, image: TestWindow) -> [(String, ResponsesRequest)] {
        func base(_ withImage: Bool = false) -> ResponsesRequest {
            var r = ResponsesRequest(model: model, instructions: "Reply with one word.", userText: withImage ? "What colour is the image background?" : "Say OK.")
            if withImage { r.imageDataURL = image.dataURL }
            return r
        }
        var out: [(String, ResponsesRequest)] = [("baseline_text", base()), ("baseline_image", base(true))]
        for e in ["none", "minimal", "low"] {
            var r = base(); r.reasoningEffort = e; out.append(("reasoning.effort=\(e)", r))
        }
        for d in ["low", "high", "auto", "original"] {
            var r = base(true); r.imageDetail = d; out.append(("image.detail=\(d)", r))
        }
        for t in ["priority", "flex"] {
            var r = base(); r.serviceTier = t; out.append(("service_tier=\(t)", r))
        }
        var neg1 = base(); neg1.extraTopLevel = ["max_output_tokens": "64"]; out.append(("control:max_output_tokens(expect reject)", neg1))
        var neg2 = base(); neg2.systemRoleMessage = "Be brief."; out.append(("control:system_role_message(expect reject)", neg2))
        return out
    }
}

public enum ResultsWriter {
    public static func write<T: Encodable>(_ value: T, dir: URL, name: String) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let url = dir.appendingPathComponent("chatgpt-\(name)-\(f.string(from: Date())).json")
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(value).write(to: url, options: .atomic)
        return url
    }
}
