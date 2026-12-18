import AppCore
import Foundation
import Observation

/// "Other AI tools" in Safety and privacy: the service follows the
/// setting, access tokens are made and withdrawn here, and the page shows
/// what to paste into another tool and which tools are connected now.
///
/// - The setting reaches `apply(enabled:)` through the settings effects, so
///   turning it off anywhere cuts every connected tool off at once.
/// - A new token is shown once (`newToken`) and never again: only its
///   digest is kept. Withdrawing a token ends its connections.
/// - Hosted runs (Antigravity) are not listed: they are this app's own.
@MainActor @Observable
public final class OtherToolsModel {
    /// A token just made, with the entry to paste. Shown until dismissed.
    public struct NewToken: Hashable, Sendable, Identifiable {
        public let info: AccessTokenInfo
        public let token: String
        public let configuration: String
        public var id: String { info.id }
    }

    public enum Problem: Hashable, Sendable {
        /// The local socket could not be set up; the service stays off.
        case cannotListen
        /// The keychain could not be read or written.
        case keychain
        /// The name for a token is empty or too long.
        case badName
    }

    /// The service takes connections from other AI tools now.
    public private(set) var enabled = false
    public private(set) var tokens: [AccessTokenInfo] = []
    /// Other AI tools connected now with a valid token.
    public private(set) var clients: [MCPClient] = []
    public private(set) var newToken: NewToken?
    public private(set) var problem: Problem?

    @ObservationIgnored public let host: MCPHost
    /// The helper other tools start (`zydive-mcp` inside the app).
    @ObservationIgnored public let helperPath: String
    @ObservationIgnored private var last: Task<Void, Never>?

    public init(host: MCPHost, helperPath: String) {
        self.host = host
        self.helperPath = helperPath
    }

    /// Follows the setting. Changes are applied in the order they come, so
    /// a quick on, off, on ends up on.
    public func apply(enabled on: Bool) async {
        let previous = last
        let host = host
        let task = Task { @MainActor [weak self] in
            await previous?.value
            do {
                try await host.setEnabled(on)
                if self?.problem == .cannotListen { self?.problem = nil }
            } catch {
                self?.problem = .cannotListen
            }
            self?.enabled = host.isEnabled
            await self?.refresh()
        }
        last = task
        await task.value
    }

    /// Reads the tokens and the connected tools again.
    public func refresh() async {
        do {
            tokens = try await host.tokens.list()
            if problem == .keychain { problem = nil }
        } catch {
            tokens = []
            problem = .keychain
        }
        clients = await host.clients().filter { !$0.isHosted }.sorted { $0.label < $1.label }
    }

    /// Makes a token named `name` (the name the island shows for the tool).
    @discardableResult
    public func issue(name: String) async -> NewToken? {
        do {
            let (info, token) = try await host.tokens.issue(label: name)
            let made = NewToken(info: info, token: token, configuration: configuration(token: token))
            newToken = made
            problem = nil
            await refresh()
            return made
        } catch {
            problem = error == .invalidLabel ? .badName : .keychain
            return nil
        }
    }

    /// The new token was copied or the sheet closed: it is not shown again.
    public func dismissNewToken() {
        newToken = nil
    }

    /// Withdraws a token: it is refused from now on and its tools are cut off.
    public func revoke(_ id: String) async {
        do {
            try await host.revoke(tokenID: id)
        } catch {
            problem = .keychain
        }
        if newToken?.info.id == id { newToken = nil }
        await refresh()
    }

    /// Connections came or went.
    public func handle(_ event: MCPEvent) {
        switch event {
        case .connected, .disconnected:
            Task { await refresh() }
        case .engine:
            break
        }
    }

    /// The server entry other tools take (the usual `mcpServers` form),
    /// with `token`, or a placeholder for the page.
    public func configuration(token: String? = nil) -> String {
        Self.configuration(helperPath: helperPath, token: token)
    }

    public nonisolated static let tokenPlaceholder = "PASTE_YOUR_TOKEN"

    public nonisolated static func configuration(helperPath: String, token: String?) -> String {
        let entry: [String: Any] = [
            "mcpServers": [
                Brand.slug: [
                    "command": helperPath,
                    "env": [MCPProtocol.tokenVariable: token ?? tokenPlaceholder],
                ]
            ]
        ]
        guard
            let data = try? JSONSerialization.data(
                withJSONObject: entry, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
