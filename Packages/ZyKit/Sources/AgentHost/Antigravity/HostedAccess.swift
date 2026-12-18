import Foundation
import Security
import Synchronization

/// One-time admissions to the MCP server for processes this app starts
/// itself (Antigravity, `agy`).
///
/// The app opens an admission before it starts agy and writes its
/// reference (`zyh_` + 43 base64url characters) into agy's per-run MCP
/// configuration, as the helper's `ZYDIVE_TOKEN`. The reference alone is
/// not enough, so the file holds nothing another program could use:
///
/// - it is refused until the admission is bound to the started process
///   (`bind`), and from any connection whose peer is not that process or a
///   descendant of it (the kernel's `LOCAL_PEERPID`, then parent links);
/// - it is refused for good once the run ends (`close`);
/// - only its SHA-256 digest is kept, compared in constant time.
///
/// Connections admitted this way act with origin `.agy`: every action
/// still goes through the safety gate and always asks the user.
public final class HostedAccess: Sendable {
    public static let prefix = "zyh_"

    /// What the caller writes into the run's configuration. `reference` is
    /// shown to nobody and never logged.
    public struct Ticket: Hashable, Sendable {
        public let id: String
        public let reference: String
    }

    struct Admission: Hashable, Sendable {
        let id: String
        let label: String
        let imagesShown: Bool
    }

    private struct Entry {
        let digest: Data
        let label: String
        let imagesShown: Bool
        var root: pid_t?
    }

    private let entries = Mutex<[String: Entry]>([:])
    private let lineage: @Sendable (_ pid: pid_t, _ root: pid_t) -> Bool

    public init() {
        self.lineage = { ProcessTree.isDescendant($0, of: $1) }
    }

    /// - Parameter lineage: whether a peer pid descends from the started
    ///   process; tests replace the process table walk.
    init(lineage: @escaping @Sendable (_ pid: pid_t, _ root: pid_t) -> Bool) {
        self.lineage = lineage
    }

    /// A new admission named `label` (what the island shows as the tool
    /// that operates). Nothing is admitted with it until `bind`.
    public func open(label: String, imagesShown: Bool) throws(AccessTokenError) -> Ticket {
        let name = AccessTokens.cleanLabel(label)
        guard !name.isEmpty, name.count <= AccessTokens.maxLabel else { throw .invalidLabel }
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw .randomUnavailable
        }
        let reference = Self.prefix + AccessTokens.base64URL(Data(bytes))
        let id = UUID().uuidString.lowercased()
        let entry = Entry(digest: AccessTokens.digest(reference), label: name, imagesShown: imagesShown, root: nil)
        entries.withLock { $0[id] = entry }
        return Ticket(id: id, reference: reference)
    }

    /// Ties the admission to the process started for it. Only that process
    /// and its descendants are admitted.
    public func bind(_ id: String, root: pid_t) {
        entries.withLock { all in
            guard root > 1, all[id] != nil, all[id]?.root == nil else { return }
            all[id]?.root = root
        }
    }

    /// Ends the admission for good.
    public func close(_ id: String) {
        _ = entries.withLock { $0.removeValue(forKey: id) }
    }

    /// True while any admission is open.
    public var hasOpen: Bool { entries.withLock { !$0.isEmpty } }

    /// Whether the admission with this id is still open.
    public func isOpen(_ id: String) -> Bool { entries.withLock { $0[id] != nil } }

    /// The admission `presented` names, when it is open and bound and
    /// `peer` is the bound process or one of its descendants.
    func admit(_ presented: String?, peer: pid_t?) -> Admission? {
        guard let presented, Self.looksLikeReference(presented), let peer else { return nil }
        let d = AccessTokens.digest(presented)
        let candidates = entries.withLock { all in
            // Every digest is compared, so the time taken says nothing
            // about which one matched.
            var match: (id: String, entry: Entry)?
            for (id, e) in all where AccessTokens.constantTimeEqual(e.digest, d) { match = (id, e) }
            return match
        }
        guard let (id, entry) = candidates, let root = entry.root, lineage(peer, root) else { return nil }
        return Admission(id: id, label: entry.label, imagesShown: entry.imagesShown)
    }

    static func looksLikeReference(_ s: String) -> Bool {
        s.hasPrefix(prefix) && AccessTokens.looksLikeToken(AccessTokens.prefix + s.dropFirst(prefix.count))
    }
}
