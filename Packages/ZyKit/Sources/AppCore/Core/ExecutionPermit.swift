import Foundation

/// Proof that the safety gate (and the user, when asked) approved one line.
///
/// Every input path takes a permit: `InputBackend.perform` cannot be called
/// without one, and a permit can only be created inside `AppCore`, by the
/// command runner after the checks passed. Other modules (MacBridge, the MCP
/// server, Antigravity hosting, realtime voice) can only redeem permits, so
/// none of them can skip the safety checks.
///
/// A permit is bound to one parsed line (its unique id and text), one target
/// process and a mode that performs input, and it can be redeemed exactly
/// once. Any redeem attempt uses it up, including a failed one: a backend
/// that presents it for the wrong line or target has a bug, and the permit
/// must not stay usable after that.
public final class ExecutionPermit: @unchecked Sendable {
    // @unchecked: the only mutable state, `redeemed`, is guarded by `lock`;
    // everything else is immutable.

    public let lineID: UUID
    public let canonical: String
    public let target: TargetProcess
    public let mode: RunMode
    public let origin: RequestOrigin

    private let lock = NSLock()
    private var redeemed = false

    /// Issued by the command runner only. Returns nil for modes that never
    /// perform input (explain, dry run), so such a permit cannot exist.
    init?(line: ParsedLine, target: TargetProcess, mode: RunMode, origin: RequestOrigin) {
        guard mode.performsInput else { return nil }
        self.lineID = line.id
        self.canonical = line.canonical
        self.target = target
        self.mode = mode
        self.origin = origin
    }

    /// Whether the permit was already presented.
    public var isUsed: Bool { lock.withLock { redeemed } }

    /// Uses the permit up for `line` on `target` in `mode`. Throws when the
    /// permit was used before, or when anything differs from what it was
    /// issued for. The permit is used up either way.
    public func redeem(for line: ParsedLine, target: TargetProcess, mode: RunMode) throws(PermitError) {
        let firstUse = lock.withLock {
            let first = !redeemed
            redeemed = true
            return first
        }
        guard firstUse else { throw .alreadyUsed }
        guard mode.performsInput else { throw .modeForbidsInput }
        guard line.id == lineID, line.canonical == canonical else { throw .wrongLine }
        guard target == self.target else { throw .wrongTarget }
        guard mode == self.mode else { throw .wrongMode }
    }
}

public enum PermitError: Error, Hashable, Sendable {
    case alreadyUsed
    case wrongLine
    case wrongTarget
    case wrongMode
    case modeForbidsInput

    /// The failure code an input backend reports for this error.
    public var failureCode: FailureCode {
        self == .modeForbidsInput ? .modeForbidsInput : .permitRejected
    }
}
