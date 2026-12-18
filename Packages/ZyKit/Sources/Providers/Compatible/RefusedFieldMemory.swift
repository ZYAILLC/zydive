import AppCore
import Foundation
import Synchronization

/// Which server and model a refused field belongs to: the vendor entry,
/// its base address (a custom vendor at another address is another server)
/// and the model name.
public struct RefusedFieldKey: Hashable, Sendable {
    public var vendor: String
    public var address: String
    public var model: String

    public init(vendor: String, address: String, model: String) {
        self.vendor = vendor
        self.address = address
        self.model = model
    }

    public init(vendor: VendorDescriptor, model: String) {
        self.init(vendor: vendor.id, address: vendor.baseURL?.normalized ?? "", model: model)
    }

    /// The key in the stored table.
    var storageKey: String { "\(vendor)\n\(address)\n\(model)" }
}

/// Optional request fields a server answered with a 400 for, so later
/// requests leave them out from the start.
public protocol RefusedFieldMemory: Sendable {
    func refusedFields(for key: RefusedFieldKey) -> Set<String>
    func remember(_ fields: Set<String>, for key: RefusedFieldKey)
    /// Forgets what was remembered for `vendor` (all addresses and models),
    /// for example after the user changes its address or asks to try again.
    func forget(vendor: String)
}

/// The refused fields, kept on this Mac in the settings backend under one
/// key of its own (not part of the versioned settings value): a JSON object
/// from server-and-model to field names. Field names only; no request
/// content. At most `limit` servers-and-models are kept; the oldest entry
/// goes first.
public final class StoredRefusedFields: RefusedFieldMemory {
    public static let defaultsKey = "providers.compatible.refusedFields"
    public static let limit = 200

    private struct Table: Codable {
        /// Storage key → field names, sorted.
        var fields: [String: [String]] = [:]
        /// Storage keys, oldest first.
        var order: [String] = []
    }

    private let backend: any SettingsBackend
    private let table: Mutex<Table>

    public init(backend: any SettingsBackend) {
        self.backend = backend
        let stored = backend.data(forKey: Self.defaultsKey).flatMap { try? JSONDecoder().decode(Table.self, from: $0) }
        table = Mutex(stored ?? Table())
    }

    public func refusedFields(for key: RefusedFieldKey) -> Set<String> {
        table.withLock { Set($0.fields[key.storageKey] ?? []) }
    }

    public func remember(_ fields: Set<String>, for key: RefusedFieldKey) {
        guard !fields.isEmpty else { return }
        table.withLock { table in
            let id = key.storageKey
            let merged = Set(table.fields[id] ?? []).union(fields)
            table.fields[id] = merged.sorted()
            table.order.removeAll { $0 == id }
            table.order.append(id)
            while table.order.count > Self.limit {
                table.fields[table.order.removeFirst()] = nil
            }
            save(table)
        }
    }

    public func forget(vendor: String) {
        table.withLock { table in
            let prefix = vendor + "\n"
            let gone = table.order.filter { $0.hasPrefix(prefix) }
            guard !gone.isEmpty else { return }
            for id in gone { table.fields[id] = nil }
            table.order.removeAll { $0.hasPrefix(prefix) }
            save(table)
        }
    }

    /// Writes `table` while the lock is held, so writes land in order.
    private func save(_ table: Table) {
        guard let data = try? JSONEncoder().encode(table) else { return }
        backend.set(data, forKey: Self.defaultsKey)
    }
}
