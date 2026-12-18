import AppCore
import Foundation

/// The tools other AI tools see. Descriptions are English: they go to the
/// tool's model, not to the user.
enum MCPTools {
    static let look = Brand.slug + "_look"
    static let act = Brand.slug + "_act"
    static let ask = Brand.slug + "_ask"
    static let say = Brand.slug + "_say"
    static let draw = Brand.slug + "_draw"
    static let done = Brand.slug + "_done"

    static let names: Set<String> = [look, act, ask, say, draw, done]
    /// Lines per `zydive_act` call.
    static let maxActLines = 6
    static let maxDrawLines = 12
    static let maxText = 2000

    static let actCommands = """
        Commands (coordinates are pixels of the last \(look) screenshot, origin top left; #N are rows \
        of its element table):
        click X Y [left|right|middle] [xN] | double X Y | move X Y | drag X1 Y1 X2 Y2
        scroll X Y DX DY            (DY > 0 scrolls down)
        click #N | focus #N | type #N "text"
        type "text"                 (into the focused field; \\n for a new line)
        press KEY[+KEY]             (press cmd+l, press return)
        hold KEY | release KEY | release all | hold mouse | release mouse
        open "App name" | open "https://example.com" | open "mailto:a@example.com" (draft only)
        copy X Y W H                (that part of the screenshot to the clipboard)
        wait MS                     (at most 10000)
        """

    static var definitions: [JSONValue] {
        [
            tool(
                look,
                "See the screen: a screenshot (password fields are blacked out; none is returned while a "
                    + "password field has focus or capture is paused), the app in front and the numbered element "
                    + "table. Call it before \(act); #N and coordinates refer to the latest look. "
                    + "Optional zoom [x, y, w, h] returns that part enlarged; coordinates stay those of the "
                    + "whole screenshot.",
                properties: [
                    "zoom": [
                        "type": "array", "items": ["type": "integer"], "minItems": 4, "maxItems": 4,
                        "description": "x, y, width, height in screenshot pixels",
                    ]
                ], required: [], readOnly: true),
            tool(
                act,
                "Operate the computer with 1 to \(maxActLines) command lines, run in order; the first line "
                    + "that does not run ends the call. The user must allow each action in \(Brand.appName) "
                    + "before it runs, and may decline; the call waits for the answer. Returns each line's "
                    + "result and a new look.\n" + actCommands,
                properties: [
                    "lines": [
                        "type": "array", "items": ["type": "string"], "minItems": 1, "maxItems": .int(Int64(maxActLines)),
                    ]
                ], required: ["lines"], readOnly: false),
            tool(
                ask,
                "Ask the user a question in \(Brand.appName), with up to 4 short options. Returns the answer, "
                    + "or that the user dismissed it. Never ask for passwords or codes.",
                properties: [
                    "question": ["type": "string"],
                    "options": ["type": "array", "items": ["type": "string"], "maxItems": 4],
                ], required: ["question"], readOnly: true),
            tool(
                say,
                "Show the user a short message in \(Brand.appName). No links; never ask for passwords or codes.",
                properties: ["text": ["type": "string"]], required: ["text"], readOnly: true),
            tool(
                draw,
                "Point things out on the screen overlay with drawing lines (point X Y \"label\", point #N, clear). "
                    + "Nothing is clicked.",
                properties: [
                    "lines": ["type": "array", "items": ["type": "string"], "minItems": 1, "maxItems": .int(Int64(maxDrawLines))]
                ], required: ["lines"], readOnly: true),
            tool(
                done,
                "Say the work is finished, with a one-line summary for the user.",
                properties: ["summary": ["type": "string"]], required: ["summary"], readOnly: true),
        ]
    }

    private static func tool(
        _ name: String, _ description: String, properties: [String: JSONValue], required: [String], readOnly: Bool
    ) -> JSONValue {
        [
            "name": .string(name),
            "description": .string(description),
            "inputSchema": [
                "type": "object",
                "properties": .object(properties),
                "required": .array(required.map { .string($0) }),
                "additionalProperties": false,
            ],
            "annotations": [
                "readOnlyHint": .bool(readOnly),
                "destructiveHint": .bool(!readOnly),
                "openWorldHint": .bool(!readOnly),
            ],
        ]
    }

    // MARK: arguments

    enum ArgumentError: Error, Hashable {
        case invalid(String)
        var message: String {
            switch self {
            case .invalid(let s): s
            }
        }
    }

    static func strings(_ args: [String: JSONValue], _ key: String, max: Int, min: Int = 0) throws(ArgumentError)
        -> [String]
    {
        guard let value = args[key] else {
            if min > 0 { throw .invalid("\(key) is required") }
            return []
        }
        guard let array = value.arrayValue else { throw .invalid("\(key) must be an array of strings") }
        guard array.count >= min, array.count <= max else {
            throw .invalid("\(key) must have \(min) to \(max) items")
        }
        var out: [String] = []
        for item in array {
            guard let s = item.stringValue else { throw .invalid("\(key) must be an array of strings") }
            guard s.count <= maxText else { throw .invalid("\(key) items are at most \(maxText) characters") }
            out.append(s)
        }
        return out
    }

    static func string(_ args: [String: JSONValue], _ key: String) throws(ArgumentError) -> String {
        guard let s = args[key]?.stringValue, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw .invalid("\(key) must be a non-empty string")
        }
        guard s.count <= maxText else { throw .invalid("\(key) is at most \(maxText) characters") }
        return s
    }

    static func zoom(_ args: [String: JSONValue]) throws(ArgumentError) -> PixelRect? {
        guard let value = args["zoom"], value != .null else { return nil }
        guard let a = value.arrayValue, a.count == 4 else { throw .invalid("zoom must be [x, y, w, h]") }
        var n: [Int] = []
        for v in a {
            guard let i = v.intValue, i >= -100_000, i <= 100_000 else { throw .invalid("zoom must be [x, y, w, h]") }
            n.append(Int(i))
        }
        guard n[2] > 0, n[3] > 0 else { throw .invalid("zoom width and height must be positive") }
        return PixelRect(x: n[0], y: n[1], width: n[2], height: n[3])
    }

    static func checkKnown(_ args: [String: JSONValue], _ keys: Set<String>) throws(ArgumentError) {
        if let extra = args.keys.sorted().first(where: { !keys.contains($0) }) {
            throw .invalid("unknown argument \(extra)")
        }
    }
}
