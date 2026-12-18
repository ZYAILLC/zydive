import AppCore
import Foundation

/// One message on a WebSocket.
public enum WireSocketMessage: Hashable, Sendable {
    case text(String)
    case data(Data)
}

/// The socket ended. `code` is the WebSocket close code (1006 when the
/// connection broke without one); `status` is the HTTP status when the
/// server refused the upgrade itself.
public struct WireSocketClosed: Error, Hashable, Sendable, CustomStringConvertible {
    public var code: Int
    public var reason: String?
    public var status: Int?

    public init(code: Int, reason: String? = nil, status: Int? = nil) {
        self.code = code
        self.reason = reason.map { SecretScrubber.scrub($0, limit: 200) }
        self.status = status
    }

    public var description: String {
        var out = "socket closed (\(code))"
        if let status { out += ", HTTP \(status)" }
        if let reason, !reason.isEmpty { out += ": " + reason }
        return out
    }
}

/// An open WebSocket as the wire made it. Only `ProviderSocket` uses one.
public protocol WireSocket: Sendable {
    func send(_ message: WireSocketMessage) async throws
    /// The next message; throws `WireSocketClosed` once the socket ended.
    func receive() async throws -> WireSocketMessage
    /// Closes at once; pending `receive` calls throw.
    func close(code: Int) async
}

/// A wire that can also open WebSockets for cleared requests.
public protocol SocketWire: NetworkWire {
    func openSocket(_ request: ClearedRequest) async throws -> any WireSocket
}

/// The wire cannot open WebSockets.
public struct SocketsUnsupported: Error, Hashable, Sendable {}

extension ProviderTransport {
    /// Opens a WebSocket to `vendor` once every check of `send` passes (the
    /// request's method and body are ignored: an upgrade has none). The
    /// `https`/`http` address becomes `wss`/`ws` on the wire.
    ///
    /// Everything sent later goes through the returned `ProviderSocket`,
    /// which checks the consent again before each message and refuses
    /// images on a socket that did not declare screenshots.
    public func openSocket(_ request: ProviderRequest, to vendor: VendorDescriptor) async throws -> ProviderSocket {
        let start = clock()
        var upgrade = request
        upgrade.method = .get
        upgrade.body = nil
        do {
            let cleared = try await clear(upgrade, for: vendor)
            guard let sockets = wire as? any SocketWire else { throw SocketsUnsupported() }
            let socket = try await sockets.openSocket(cleared)
            await record(vendor, outcome: "socket_opened", start: start)
            // `clear` refused a vendor without an address, so there is one.
            let scope = ConsentScope(vendor: vendor.id, address: vendor.baseURL!, categories: request.carries)
            return ProviderSocket(socket: socket, consents: consents, scope: scope)
        } catch let refusal as TransportRefusal {
            await record(vendor, outcome: "refused", reason: refusal.code, start: start)
            throw refusal
        } catch {
            await record(vendor, outcome: "failed", reason: "socket", start: start)
            throw error
        }
    }
}

/// A WebSocket the transport opened after its checks. Each `send` checks
/// the consent again (it may have been withdrawn meanwhile; the socket is
/// then closed and the message not sent) and refuses images when the
/// socket was not opened for screenshots.
public struct ProviderSocket: Sendable {
    private let socket: any WireSocket
    private let consents: any ConsentChecking
    public let scope: ConsentScope

    init(socket: any WireSocket, consents: any ConsentChecking, scope: ConsentScope) {
        self.socket = socket
        self.consents = consents
        self.scope = scope
    }

    public func send(_ text: String) async throws {
        if case .needed(let need) = consents.check(scope) {
            await socket.close(code: 1000)
            throw TransportRefusal.consentNeeded(vendor: scope.vendor, need)
        }
        if !scope.categories.contains(.screenshots), ImageSniffer.containsImage(Data(text.utf8)) {
            throw TransportRefusal.undeclaredImage
        }
        try await socket.send(.text(text))
    }

    public func receive() async throws -> WireSocketMessage {
        try await socket.receive()
    }

    public func close(code: Int = 1000) async {
        await socket.close(code: code)
    }
}
