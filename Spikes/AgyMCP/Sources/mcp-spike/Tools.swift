import Foundation

/// The two spike tools. `zydive_click` only records the target; nothing is
/// ever clicked on the real machine.
final class Tools: @unchecked Sendable {
    static let names: Set<String> = ["zydive_look", "zydive_click"]

    static let instructions = """
        ZyDive tools for operating a (test) computer screen. Call zydive_look first to get a screenshot \
        and the element table, then zydive_click with a target from that table.
        """

    static let definitions: [JSONValue] = [
        [
            "name": "zydive_look",
            "title": "Look at the screen",
            "description": .string("""
                Returns a screenshot of the user's current screen (PNG image) plus a text table of UI elements \
                (#N, role, label, frame in screenshot pixels, origin top-left). Some text, such as codes, is visible \
                only in the image. Call this before clicking.
                """),
            "inputSchema": ["type": "object", "additionalProperties": false],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "zydive_click",
            "title": "Click",
            "description": .string("""
                Clicks one target on the screen. target is either an element number from the latest \
                zydive_look table, written "#N" (for example "#2"), or screenshot pixel coordinates "x,y" \
                (for example "640,400").
                """),
            "inputSchema": [
                "type": "object",
                "properties": [
                    "target": [
                        "type": "string",
                        "description": "\"#N\" from the element table, or \"x,y\" in screenshot pixels.",
                        "maxLength": 32,
                    ],
                ],
                "required": ["target"],
                "additionalProperties": false,
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": false, "openWorldHint": false],
        ],
    ]

    let log: RunLog
    let screen: FakeScreen
    let authStatus: TokenStore.Status
    let authBypass: Bool
    let lookDelayMs: Int

    init(log: RunLog, environment env: [String: String]) {
        self.log = log
        self.screen = FakeScreen.forRun(log.runDir)
        self.authStatus = TokenStore.check(reference: env["ZYDIVE_TOKEN"])
        self.authBypass = env["ZYDIVE_SPIKE_ALLOW_NO_TOKEN"] == "1" && env["ZYDIVE_TOKEN"] == nil
        self.lookDelayMs = min(10_000, max(0, Int(env["ZYDIVE_SPIKE_LOOK_DELAY_MS"] ?? "") ?? 0))
        log.result(["event": "auth", "status": .string(authStatus.rawValue), "test_bypass": .bool(authBypass)])
    }

    var authorized: Bool { authStatus == .ok || authBypass }

    /// Returns nil when the call was cancelled (the server then sends nothing).
    func call(name: String, arguments: [String: JSONValue], callID: JSONValue,
              isCancelled: @Sendable () -> Bool) -> JSONValue? {
        guard authorized else {
            log.result(["event": "denied", "tool": .string(name), "call_id": callID, "auth": .string(authStatus.rawValue)])
            return Self.toolError("Not authorized: the ZyDive session token is missing, invalid or expired. Ask the user to start the task from ZyDive again.")
        }
        switch name {
        case "zydive_look": return look(arguments, callID: callID, isCancelled: isCancelled)
        case "zydive_click": return click(arguments, callID: callID)
        default: return Self.toolError("Unknown tool \(name)")
        }
    }

    private func look(_ args: [String: JSONValue], callID: JSONValue, isCancelled: @Sendable () -> Bool) -> JSONValue? {
        if !args.isEmpty {
            return Self.toolError("zydive_look takes no arguments.")
        }
        // Optional artificial latency, test-only (used to exercise cancellation).
        var waited = 0
        while waited < lookDelayMs {
            if isCancelled() { return nil }
            usleep(20_000)
            waited += 20
        }
        let t0 = log.monoMs()
        guard let png = screen.renderPNG() else {
            return Self.toolError("Screen capture failed.")
        }
        let renderMs = log.monoMs() - t0
        if isCancelled() { return nil }
        log.result([
            "event": "look", "call_id": callID, "code": .string(screen.code),
            "png_sha256": .string(png.sha256Hex), "png_bytes": .int(Int64(png.count)),
            "width": .int(Int64(FakeScreen.width)), "height": .int(Int64(FakeScreen.height)),
            "render_ms": .double(renderMs),
            "buttons": .array(screen.elements.filter { $0.role == "button" }.map {
                ["index": .int(Int64($0.index)), "label": .string($0.label)]
            }),
        ])
        return [
            "content": [
                ["type": "image", "data": .string(png.base64EncodedString()), "mimeType": "image/png"],
                ["type": "text", "text": .string(screen.elementTable())],
            ],
            "isError": false,
        ]
    }

    private func click(_ args: [String: JSONValue], callID: JSONValue) -> JSONValue {
        let extra = Set(args.keys).subtracting(["target"])
        guard extra.isEmpty else { return Self.toolError("Unknown argument(s): \(extra.sorted().joined(separator: ", ")).") }
        guard let raw = args["target"]?.stringValue else {
            return Self.toolError("target is required: \"#N\" or \"x,y\".")
        }
        let target = raw.trimmingCharacters(in: .whitespaces)
        guard target.count <= 32 else { return Self.toolError("target is too long.") }
        var resolved: FakeScreen.Element?
        var point: (Int, Int)?
        if target.hasPrefix("#") {
            guard let n = Int(target.dropFirst()), let e = screen.elements.first(where: { $0.index == n }) else {
                log.result(["event": "click_rejected", "call_id": callID, "target": .string(target)])
                return Self.toolError("No element \(target) in the current table. Call zydive_look and use a listed #N.")
            }
            resolved = e
            point = e.center
        } else {
            let cleaned = target.trimmingCharacters(in: CharacterSet(charactersIn: "()"))
            let parts = cleaned.split(whereSeparator: { $0 == "," || $0 == " " }).map(String.init)
            guard parts.count == 2, let x = Int(parts[0]), let y = Int(parts[1]) else {
                log.result(["event": "click_rejected", "call_id": callID, "target": .string(target)])
                return Self.toolError("target must be \"#N\" or \"x,y\" (integers).")
            }
            guard x >= 0, y >= 0, x < FakeScreen.width, y < FakeScreen.height else {
                log.result(["event": "click_rejected", "call_id": callID, "target": .string(target)])
                return Self.toolError("Point \(x),\(y) is outside the \(FakeScreen.width)x\(FakeScreen.height) screenshot.")
            }
            point = (x, y)
            resolved = screen.hit(x: x, y: y)
        }
        let p = point!
        log.result([
            "event": "click", "call_id": callID, "target": .string(target),
            "x": .int(Int64(p.0)), "y": .int(Int64(p.1)),
            "resolved_index": resolved.map { .int(Int64($0.index)) } ?? .null,
            "resolved_role": resolved.map { .string($0.role) } ?? .null,
            "resolved_label": resolved.map { .string($0.label) } ?? .null,
        ])
        let what = resolved.map { "#\($0.index) \($0.role) \"\($0.label)\"" } ?? "empty desktop area"
        return [
            "content": [["type": "text", "text": .string("Clicked \(what) at \(p.0),\(p.1). (Spike: recorded only, no real click.)")]],
            "isError": false,
        ]
    }

    static func toolError(_ text: String) -> JSONValue {
        ["content": [["type": "text", "text": .string(text)]], "isError": true]
    }
}
