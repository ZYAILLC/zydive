import AppCore
import Foundation
import Synchronization

/// One open WebSocket as the wire hands it out. Text messages only (the
/// realtime protocols send JSON); a binary message from the server is read
/// as UTF-8.
public protocol SocketConnection: Sendable {
    func send(_ text: String) async throws
    /// The next message. Throws when the connection closed or failed.
    func receive() async throws -> String
    /// Closes at once. Waiting sends and receives throw.
    func close()
}

/// Why a WebSocket could not be opened or stopped working.
public enum SocketFailure: Error, Hashable, Sendable, CustomStringConvertible {
    /// The server answered the opening handshake with this HTTP status.
    case handshake(status: Int, headers: [String: String])
    /// The connection closed (by the server, or it dropped), with the
    /// server's close reason when it gave one (scrubbed of secrets).
    case closed(code: Int, reason: String? = nil)
    /// This wire cannot open WebSockets.
    case unsupported

    public var description: String {
        switch self {
        case .handshake(let status, _): "handshake refused (\(status))"
        case .closed(let code, _): "closed (\(code))"
        case .unsupported: "websockets unsupported"
        }
    }
}

extension NetworkWire {
    /// Wires that only speak HTTP refuse sockets.
    public func openSocket(_ request: ClearedRequest) async throws -> any SocketConnection {
        throw SocketFailure.unsupported
    }
}

/// A WebSocket the provider transport opened after its checks. Every
/// message out is checked again: the consent must still hold (the user may
/// withdraw it mid-session; the socket then closes), and a message with an
/// image needs a connection that declared screenshots.
public final class ProviderSocket: Sendable {
    public let vendor: String
    /// The kinds of user content this connection was agreed for.
    public let carries: Set<ConsentCategory>
    private let connection: any SocketConnection
    private let consents: any ConsentChecking
    private let scope: ConsentScope
    /// Set when a send was refused for lack of consent; the socket is
    /// closed then, and reading reports this refusal rather than the close.
    private let refusal = Mutex<TransportRefusal?>(nil)

    init(vendor: String, connection: any SocketConnection, consents: any ConsentChecking, scope: ConsentScope) {
        self.vendor = vendor
        self.carries = scope.categories
        self.connection = connection
        self.consents = consents
        self.scope = scope
    }

    public func send(_ text: String) async throws {
        if case .needed(let need) = consents.check(scope) {
            let refused = TransportRefusal.consentNeeded(vendor: vendor, need)
            refusal.withLock { $0 = refused }
            connection.close()
            throw refused
        }
        if !carries.contains(.screenshots), ImageSniffer.containsImage(Data(text.utf8)) {
            throw TransportRefusal.undeclaredImage
        }
        try await connection.send(text)
    }

    public func receive() async throws -> String {
        do {
            return try await connection.receive()
        } catch {
            if let refused = refusal.withLock({ $0 }) { throw refused }
            throw error
        }
    }

    public func close() {
        connection.close()
    }
}
