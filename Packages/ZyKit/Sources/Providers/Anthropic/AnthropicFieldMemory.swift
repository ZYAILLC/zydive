import Foundation
import Synchronization

/// Remembers which models refused the optional request fields (the
/// thinking settings and the refusal fallback), so later requests to them
/// leave the fields out instead of failing and retrying each time.
///
/// Entries are keyed by vendor, address and model. The app passes in what
/// it saved before and saves again in `onChange`; the entries hold no user
/// content and no key.
public final class AnthropicFieldMemory: Sendable {
    private let plain: Mutex<Set<String>>
    private let onChange: @Sendable (Set<String>) -> Void

    public init(remembered: Set<String> = [], onChange: @escaping @Sendable (Set<String>) -> Void = { _ in }) {
        plain = Mutex(remembered)
        self.onChange = onChange
    }

    /// Every remembered entry.
    public var remembered: Set<String> { plain.withLock { $0 } }

    /// The entry for `model` at `vendor`'s address.
    public static func key(vendor: VendorDescriptor, model: String) -> String {
        "\(vendor.id)|\(vendor.baseURL?.normalized ?? "")|\(model)"
    }

    /// Whether requests to `key` must leave the optional fields out.
    public func refusesOptionalFields(_ key: String) -> Bool {
        plain.withLock { $0.contains(key) }
    }

    /// Records that `key` refused the optional fields.
    func rememberRefusal(_ key: String) {
        let changed: Set<String>? = plain.withLock { set in
            set.insert(key).inserted ? set : nil
        }
        if let changed { onChange(changed) }
    }

    /// Forgets every entry (for example after the user changes the model list).
    public func forgetAll() {
        let changed: Bool = plain.withLock { set in
            defer { set.removeAll() }
            return !set.isEmpty
        }
        if changed { onChange([]) }
    }
}
