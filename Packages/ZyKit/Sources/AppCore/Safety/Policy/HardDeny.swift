import Foundation

/// Refusals this app adds to the ported rules: macOS system key combinations
/// (lock screen, log out, force quit) and other agents started with their
/// confirmations turned off. The ported rules only know Freefall's own agent
/// command; this app's own commands and other AI tools are recognised here.
enum HardDeny {
    // MARK: system key combinations

    static func keys(_ k: [String]) -> Set<KeyName> { Set(k.map(KeyName.init)) }

    /// Lock the screen, log out (with and without the dialog), open Force
    /// Quit. Matched when every key of one is down, with any others.
    static let systemCombos: [Set<KeyName>] = [
        keys(["control", "cmd", "q"]),  // lock screen
        keys(["cmd", "shift", "q"]),  // log out (and cmd+option+shift+q: log out immediately)
        keys(["cmd", "option", "escape"]),  // Force Quit Applications (and the frontmost app)
        keys(["control", "cmd", "power"]), keys(["control", "option", "cmd", "power"]),  // restart, shut down
        keys(["control", "cmd", "eject"]), keys(["control", "option", "cmd", "eject"]),
    ]

    /// True when the line, with the keys held now and the keys earlier lines
    /// of the round hold, puts a system combination down: a press, a held
    /// key, or a character typed under a held Cmd, Control or Option.
    static func systemCombo(_ cmd: RuleCommand, rules: GateRules, planned: Set<String>) -> Bool {
        let down = rules.keysDown(cmd, planned)
        if systemCombos.contains(where: { $0.isSubset(of: down) }) { return true }
        if cmd.types {
            let held = rules.heldKeys(planned)
            if !held.isDisjoint(with: GateRules.chordModifiers) {
                for ch in (cmd.text ?? "").unicodeScalars {
                    let chord = held.union([GateRules.typedKey(ch)])
                    if systemCombos.contains(where: { $0.isSubset(of: chord) }) { return true }
                }
            }
        }
        return false
    }

    // MARK: other agents

    enum Agent: Equatable {
        /// Starts an agent with its confirmations or sandbox turned off.
        case checksOff
        /// Starts this app's own command-line helper.
        case startsSelf
    }

    /// Command names of AI agents that can act on this computer, at a command
    /// position, with an optional path or package scope before them.
    static var agentNames: [String] {
        ["codex", "claude", "claude-code", "agy", "antigravity", "gemini", "gemini-cli", Brand.slug, Brand.helperName]
    }

    static let agentCommand: NSRegularExpression = {
        let names = agentNames.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:))
        let pattern =
            #"(?:^|(?<=[\s;&|(`'"]))(?:[^\s;&|()`'"]*[\\/])?("#
            + names.joined(separator: "|")
            + #")(?:\.exe)?['"]?(?=\s|$|[;&|)`])([^;&|`)\n\r]*)"#
        return try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }()

    /// Flags that turn off another agent's confirmations or sandbox: Codex's
    /// bypass, `--yolo`, never-ask approval and full-access sandbox; Claude
    /// Code's skip-permissions and bypass mode; Gemini and Antigravity's
    /// `--yolo` / `-y` and yolo approval mode; and the generic yes and
    /// no-confirm spellings.
    static let checksOffFlags = try! NSRegularExpression(
        pattern:
            #"(?<!\S)(?:--dangerously[\w-]*|--yolo\b|-y\b|--yes[\w-]*|--no-?confirm[\w-]*|--skip-?permissions[\w-]*|"#
            + #"--full-auto\b|--approval-mode(?:\s+|=)['"]?yolo\b|--permission-mode(?:\s+|=)['"]?bypass[\w-]*|"#
            + #"--ask-for-approval(?:\s+|=)['"]?never\b|-a\s+['"]?never\b|--sandbox(?:\s+|=)['"]?danger[\w-]*|"#
            + #"-s\s+['"]?danger[\w-]*|-c\s+['"]?approval_policy\s*=\s*['"]?never)"#,
        options: [.caseInsensitive])

    /// The typed text's verdict on other agents, or nil. The text is also read
    /// as the deny rules read it (continuations joined, quoting folded).
    static func agent(_ text: String) -> Agent? {
        let s = text.scalars
        let readings = [text, ShellText.joinContinuations(s).string, ShellText.normalizeForDeny(s).string]
        var startsSelf = false
        for reading in readings {
            let ns = reading as NSString
            for m in agentCommand.matches(in: reading, range: NSRange(location: 0, length: ns.length)) {
                let args = ns.substring(with: m.range(at: 2))
                let flagged = checksOffFlags.firstMatch(in: args, range: NSRange(location: 0, length: (args as NSString).length))
                if flagged != nil { return .checksOff }
                let name = ns.substring(with: m.range(at: 1)).lowercased()
                if name == Brand.slug || name == Brand.helperName { startsSelf = true }
            }
        }
        return startsSelf ? .startsSelf : nil
    }
}
