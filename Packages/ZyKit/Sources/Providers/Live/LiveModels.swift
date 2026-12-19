import AppCore
import Foundation

/// The realtime models of the vendors with a live backend, as the Models
/// page offers them and as a conversation picks one when the user has not.
public enum LiveModels {
    /// Model ids by vendor id, the default first.
    public static let known: [String: [String]] = [
        "openai": OpenAIRealtimeOptions.knownModels,
        "gemini": [GeminiLiveOptions.defaultModel],
        "qwen-cn": OpenAIRealtimeOptions.knownQwenModels,
    ]

    /// Each vendor's model when the user has not chosen one.
    public static var defaults: [String: String] { known.compactMapValues(\.first) }
}
