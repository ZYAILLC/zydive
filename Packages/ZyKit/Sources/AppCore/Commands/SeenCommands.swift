// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Ids of commands already taken, so a command delivered again (a resent
/// tool call, a reconnect) runs once. Memory is bounded: the oldest ids are
/// forgotten first.
public struct SeenCommands: Sendable {
    public let capacity: Int
    private var ids = Set<String>()
    private var order: [String] = []
    /// Ids refused as already taken.
    public private(set) var repeats = 0

    public init(capacity: Int = 512) { self.capacity = max(1, capacity) }

    /// True the first time an id is seen; false for a repeat.
    public mutating func take(_ id: String) -> Bool {
        guard ids.insert(id).inserted else {
            repeats += 1
            return false
        }
        order.append(id)
        if order.count > capacity { ids.remove(order.removeFirst()) }
        return true
    }

    public mutating func reset() {
        ids.removeAll()
        order.removeAll()
    }
}
