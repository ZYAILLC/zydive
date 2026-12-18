import AppCore
import Foundation

/// Opens the connection to a vendor ahead of the first task, so the first
/// request does not wait for DNS, TCP and TLS.
///
/// It sends one small GET (the vendor's model list by default) through the
/// provider transport, so the consent gate applies as to any request: with
/// no consent for the vendor nothing is sent. The request carries no user
/// content. The reply is read to its end and dropped, which leaves the
/// connection open in the session's pool for the next request to the same
/// host. A vendor warmed less than `minimumInterval` seconds ago is skipped.
public actor ConnectionWarmer {
    private let transport: ProviderTransport
    private let clock: @Sendable () -> Double
    public let minimumInterval: Double
    private var warmedAt: [String: Double] = [:]

    public init(
        transport: ProviderTransport, minimumInterval: Double = 60,
        clock: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.transport = transport
        self.minimumInterval = minimumInterval
        self.clock = clock
    }

    public enum Outcome: Hashable, Sendable {
        /// A request went out and its reply was read (any status).
        case warmed
        /// Warmed recently; nothing sent.
        case skipped
        /// The transport refused (no consent, no key) or the connection failed.
        case failed
    }

    /// Warms the connection to `vendor`. `path` defaults to the vendor's
    /// model list, else `/models`.
    @discardableResult
    public func warm(_ vendor: VendorDescriptor, path: String? = nil) async -> Outcome {
        let now = clock()
        if let last = warmedAt[vendor.id], now - last < minimumInterval { return .skipped }
        warmedAt[vendor.id] = now
        let request = ProviderRequest(
            method: .get, path: path ?? vendor.modelsEndpoint ?? "/models", headers: ["Accept": "application/json"],
            carries: [], timeout: 10)
        do {
            let response = try await transport.send(request, to: vendor)
            // Read to the end so the connection goes back to the pool instead of being closed.
            for try await _ in response.body {}
            return .warmed
        } catch {
            warmedAt[vendor.id] = nil
            return .failed
        }
    }
}
