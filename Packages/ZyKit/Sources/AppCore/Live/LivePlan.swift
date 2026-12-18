import Foundation

/// Which realtime vendor and model a live conversation uses.
public struct LivePlan: Hashable, Sendable {
    /// Vendor id from the vendor table ("openai", "gemini").
    public var vendor: String
    public var model: String

    public init(vendor: String, model: String) {
        self.vendor = vendor
        self.model = model
    }

    /// Vendors with a realtime backend, in the order one is picked when the
    /// user has not chosen: the first with a saved key.
    public static let vendors = ["openai", "gemini"]

    /// The user's live model when its vendor has a realtime backend;
    /// otherwise the first vendor in `vendors` with a saved key, with its
    /// default model from `defaults` (vendor id to model). Nil when none
    /// can be used: no key for any of them.
    public static func choose(setting: ModelChoice?, savedKeys: Set<String>, defaults: [String: String]) -> LivePlan? {
        if let s = setting, vendors.contains(s.vendor), !s.model.isEmpty {
            return LivePlan(vendor: s.vendor, model: s.model)
        }
        for vendor in vendors where savedKeys.contains(vendor) {
            guard let model = defaults[vendor], !model.isEmpty else { continue }
            return LivePlan(vendor: vendor, model: model)
        }
        return nil
    }
}
