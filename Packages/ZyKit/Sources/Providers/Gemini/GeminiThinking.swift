// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Foundation

/// The lowest-latency thinking setting for a Gemini model, for a control
/// loop where latency matters more than depth.
///
/// Rules, from Freefall's Gemini provider checked against the vendor's
/// thinking guide (2026-12-18):
/// - Gemini 2.5 Flash and Flash-Lite: `thinkingBudget: 0` (off).
///   2.5 Pro cannot turn thinking off and 2.0 models do not think: nothing
///   is sent.
/// - Gemini 3.x Flash and Flash-Lite up to 3.7: `thinkingLevel: "minimal"`.
/// - Gemini 3.x Pro: `"low"` (their lowest level; `minimal` is refused).
/// - Gemini 3.8 and later 3.x, and every Gemini 4 model: `"low"` (they
///   refuse `minimal`, and Gemini 4 cannot turn thinking off).
/// - Models that are not for planning (live, image, speech, embedding,
///   robotics): nothing is sent.
/// - A name that is not `gemini-<major>[.<minor>]...`: unknown; the
///   vendor table's entry decides (`GeminiOptions.apiKey`).
///
/// `thinkingLevel` is never combined with `thinkingBudget` (Gemini 4
/// answers 400 to both), and `thinkingLevel` is never sent to 2.x models,
/// which do not take it.
public enum GeminiThinking: Hashable, Sendable {
    /// `thinkingConfig.thinkingLevel`.
    case level(String)
    /// `thinkingConfig.thinkingBudget`.
    case budget(Int)
    /// Leave thinking at the model's default.
    case modelDefault
    /// The model name does not follow Gemini's pattern.
    case unknown

    /// Words in model names that mark models not meant for planning.
    static let otherUses = ["live", "image", "tts", "audio", "embedding", "robotics", "banana", "veo", "imagen"]

    public static func lowest(for model: String) -> GeminiThinking {
        let name = GeminiModelName.bare(model).lowercased()
        guard let version = version(of: name) else { return .unknown }
        let words = name.split(whereSeparator: { $0 == "-" || $0 == "." || $0 == "_" }).map(String.init)
        if words.contains(where: { word in otherUses.contains { word.hasPrefix($0) } }) { return .modelDefault }
        let pro = words.contains("pro")
        switch version.major {
        case ..<2:
            return .modelDefault
        case 2:
            return version.minor >= 5 && !pro && words.contains("flash") ? .budget(0) : .modelDefault
        case 3:
            if version.minor >= 8 || pro { return .level("low") }
            return .level("minimal")
        default:
            return .level("low")
        }
    }

    /// `major.minor` of `gemini-<major>[.<minor>]...`; minor 0 when absent.
    static func version(of name: String) -> (major: Int, minor: Int)? {
        guard name.hasPrefix("gemini-") else { return nil }
        let rest = name.dropFirst("gemini-".count)
        let majorDigits = rest.prefix { $0.isASCII && $0.isNumber }
        guard !majorDigits.isEmpty, let major = Int(majorDigits) else { return nil }
        var minor = 0
        let afterMajor = rest.dropFirst(majorDigits.count)
        if afterMajor.first == "." {
            let minorDigits = afterMajor.dropFirst().prefix { $0.isASCII && $0.isNumber }
            guard !minorDigits.isEmpty, let value = Int(minorDigits) else { return nil }
            minor = value
        }
        return (major, minor)
    }

    /// The `thinkingConfig` object, or nil when nothing is sent.
    public var thinkingConfig: [String: JSONValue]? {
        switch self {
        case .level(let level): ["thinkingLevel": .string(level)]
        case .budget(let budget): ["thinkingBudget": .number(Double(budget))]
        case .modelDefault, .unknown: nil
        }
    }
}

/// Model names as Gemini's model list gives them (`models/gemini-...`) and
/// as they go into a request path.
enum GeminiModelName {
    /// Without the `models/` prefix.
    static func bare(_ model: String) -> String {
        model.hasPrefix("models/") ? String(model.dropFirst("models/".count)) : model
    }

    /// True when `model` can go into the path as it is: letters, digits,
    /// `.`, `-` and `_` only, not starting with a dot, so it can neither
    /// leave the `/models/` folder nor add a query.
    static func isSafe(_ model: String) -> Bool {
        guard !model.isEmpty, model.utf8.count <= 128, !model.hasPrefix(".") else { return false }
        return model.unicodeScalars.allSatisfy { s in
            (s.value < 0x80 && (CharacterSet.alphanumerics.contains(s))) || s == "." || s == "-" || s == "_"
        }
    }
}
