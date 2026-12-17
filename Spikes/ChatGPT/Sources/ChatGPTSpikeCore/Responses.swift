import Foundation

public struct ModelEntry: Sendable, Codable {
    public var slug: String
    public var display_name: String?
    public var visibility: String?
}

public enum ModelsAPI {
    /// `GET /v1/models`, keeping `visibility == "list"` in server order.
    public static func list(apiBase: URL, token: String) async throws -> [ModelEntry] {
        let (data, resp) = try await HTTP.get(apiBase.appendingPathComponent("models"), bearer: token)
        guard resp.statusCode == 200 else { throw SpikeError.fromHTTP(status: resp.statusCode, body: data, requestID: HTTP.requestID(resp)) }
        struct Body: Decodable { var models: [ModelEntry] }
        guard let b = try? JSONDecoder().decode(Body.self, from: data) else { throw SpikeError("bad_reply", "models list has no `models` array") }
        return b.models.filter { $0.visibility == "list" }
    }
}

/// Options for one Responses request on the ChatGPT-plan route.
public struct ResponsesRequest: Sendable {
    public var model: String
    public var instructions: String
    public var userText: String
    public var imageDataURL: String?
    public var imageDetail: String?
    public var reasoningEffort: String?
    public var serviceTier: String?
    /// Fields the docs list as unsupported; only used for negative-control probes.
    public var extraTopLevel: [String: String] = [:]
    public var systemRoleMessage: String?

    public init(model: String, instructions: String, userText: String) {
        self.model = model
        self.instructions = instructions
        self.userText = userText
    }

    public func jsonBody() -> Data {
        var content: [[String: Any]] = [["type": "input_text", "text": userText]]
        if let img = imageDataURL {
            var part: [String: Any] = ["type": "input_image", "image_url": img]
            if let d = imageDetail { part["detail"] = d }
            content.append(part)
        }
        var input: [[String: Any]] = []
        if let sys = systemRoleMessage { input.append(["type": "message", "role": "system", "content": sys]) }
        input.append(["type": "message", "role": "user", "content": content])
        var body: [String: Any] = [
            "model": model, "instructions": instructions, "input": input,
            "store": false, "stream": true,
        ]
        if let e = reasoningEffort { body["reasoning"] = ["effort": e] }
        if let t = serviceTier { body["service_tier"] = t }
        for (k, v) in extraTopLevel { body[k] = Int(v).map { $0 as Any } ?? v }
        return try! JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }
}

/// Timings of one streamed response, seconds since the request was sent.
public struct StreamTiming: Sendable, Codable {
    public var headers: Double?
    public var firstByte: Double?
    public var firstDelta: Double?
    public var firstCommand: Double?
    public var completed: Double?
    public var command: DetectedCommand?
    public var text: String = ""
    public var error: String?
    public var errorParam: String?
    public var httpStatus: Int?
    public var requestID: String?
}

public enum ResponsesStream {
    /// Sends the request and parses SSE incrementally. The clock for
    /// `firstCommand` stops at the first complete, valid command line; the
    /// stream is still read to its terminal event to confirm success.
    public static func run(apiBase: URL, token: String, request: ResponsesRequest,
                           imageSize: (Int, Int), stopAtCommand: Bool = false) async -> StreamTiming {
        var timing = StreamTiming()
        var req = URLRequest(url: apiBase.appendingPathComponent("responses"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = request.jsonBody()

        let clock = ContinuousClock()
        let t0 = clock.now
        func elapsed() -> Double {
            let d = clock.now - t0
            return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        }
        guard Endpoints.allowed(req.url!) else { timing.error = "insecure_url"; return timing }

        do {
            let (bytes, response) = try await HTTP.session.bytes(for: req)
            timing.headers = elapsed()
            guard let http = response as? HTTPURLResponse else { timing.error = "network"; return timing }
            timing.httpStatus = http.statusCode
            timing.requestID = HTTP.requestID(http)
            if http.statusCode != 200 {
                var body = Data()
                for try await b in bytes { body.append(b); if body.count > 65_536 { break } }
                let e = SpikeError.fromHTTP(status: http.statusCode, body: body, requestID: timing.requestID)
                timing.error = e.code
                timing.errorParam = e.param
                return timing
            }

            var parser = SSEParser()
            var lines = TextLineSplitter()
            var completed = false
            func consider(_ line: String) {
                guard timing.firstCommand == nil,
                      let c = CommandDetector.detect(line, width: imageSize.0, height: imageSize.1) else { return }
                timing.firstCommand = elapsed()
                timing.command = c
            }

            outer: for try await b in bytes {
                if timing.firstByte == nil { timing.firstByte = elapsed() }
                for ev in parser.feed(CollectionOfOne(b)) {
                    guard let obj = (try? JSONSerialization.jsonObject(with: Data(ev.data.utf8))) as? [String: Any] else { continue }
                    let type = (obj["type"] as? String) ?? ev.event ?? ""
                    switch type {
                    case "response.output_text.delta":
                        let delta = obj["delta"] as? String ?? ""
                        if timing.firstDelta == nil { timing.firstDelta = elapsed() }
                        timing.text += delta
                        for l in lines.feed(delta) { consider(l) }
                        if stopAtCommand, timing.firstCommand != nil { break outer }
                    case "response.completed":
                        if let tail = lines.flush() { consider(tail) }
                        timing.completed = elapsed()
                        completed = true
                        break outer
                    case "response.failed":
                        let err = (obj["response"] as? [String: Any])?["error"] as? [String: Any]
                        timing.error = err?["code"] as? String ?? "response_failed"
                        break outer
                    case "response.incomplete":
                        let det = (obj["response"] as? [String: Any])?["incomplete_details"] as? [String: Any]
                        timing.error = "incomplete:" + (det?["reason"] as? String ?? "unknown")
                        break outer
                    case "response.refusal.done":
                        timing.error = "refusal"
                        break outer
                    case "error":
                        let err = obj["error"] as? [String: Any]
                        timing.error = (obj["code"] as? String) ?? (err?["code"] as? String) ?? "stream_error"
                        timing.errorParam = (obj["param"] as? String) ?? (err?["param"] as? String)
                        break outer
                    default:
                        break
                    }
                }
            }
            if !completed, timing.error == nil, !(stopAtCommand && timing.firstCommand != nil) {
                timing.error = "truncated" // stream ended without a terminal event
            }
        } catch {
            timing.error = "network: \(Redact.text(error.localizedDescription))"
        }
        return timing
    }
}
