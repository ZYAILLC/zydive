import AppCore
import Foundation
import Synchronization

@testable import Providers

/// A network that records every request handed to it and answers with a
/// fixed response (or error). If the gate works, refused requests never
/// show up here.
final class RecordingWire: NetworkWire {
    private let opened = Mutex<[ClearedRequest]>([])
    let status: Int
    let body: [Data]
    let failure: (any Error & Sendable)?

    init(status: Int = 200, body: [Data] = [Data("ok".utf8)], failure: (any Error & Sendable)? = nil) {
        self.status = status
        self.body = body
        self.failure = failure
    }

    var requests: [ClearedRequest] { opened.withLock { $0 } }

    func open(_ request: ClearedRequest) async throws -> WireResponse {
        opened.withLock { $0.append(request) }
        if let failure { throw failure }
        let pieces = body
        let stream = AsyncThrowingStream<Data, any Error> { c in
            for p in pieces { c.yield(p) }
            c.finish()
        }
        return WireResponse(status: status, headers: [:], body: stream)
    }
}

/// Keys by vendor, in memory. `onRead` runs each time a key is read.
final class FakeCredentials: CredentialSource {
    let keys: [String: Secret]
    let onRead: @Sendable () async -> Void
    private let reads = Mutex(0)

    init(_ keys: [String: String] = [:], onRead: @escaping @Sendable () async -> Void = {}) {
        self.keys = keys.mapValues { try! Secret($0) }
        self.onRead = onRead
    }

    var readCount: Int { reads.withLock { $0 } }

    func credential(for vendor: String) async throws -> Secret? {
        reads.withLock { $0 += 1 }
        await onRead()
        return keys[vendor]
    }
}

/// A log sink that keeps entries in memory.
final class MemoryLogSink: LogSink {
    private let entries = Mutex<[LogEntry]>([])
    func write(_ entry: LogEntry) async { entries.withLock { $0.append(entry) } }
    var lines: String { entries.withLock { $0.map(\.line).joined() } }
    var all: [LogEntry] { entries.withLock { $0 } }
}

/// The bundled catalog, read once.
let bundledCatalog: VendorCatalog = try! VendorCatalog.bundled()

func vendor(_ id: String) -> VendorDescriptor { bundledCatalog[id]! }

func settingsConsents() -> ConsentStore {
    ConsentStore(settings: SettingsStore(backend: MemorySettingsBackend()))
}

/// Grants `vendor` for `categories` at its own address.
func agree(_ store: ConsentStore, _ v: VendorDescriptor, _ categories: Set<ConsentCategory> = ConsentCategory.task) {
    store.grant(ConsentScope(vendor: v.id, address: v.baseURL!, categories: categories))
}

/// A fresh folder under the temporary directory.
struct ScratchFolder {
    let url = FileManager.default.temporaryDirectory.appending(
        path: "zk-providers-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }

    func cleanUp() { try? FileManager.default.removeItem(at: url) }
}
