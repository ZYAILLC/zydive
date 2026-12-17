// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Carbon
import Foundation
import Synchronization

/// A virtual key code plus the modifier flags its character needs.
public struct KeyStroke: Equatable, Sendable {
    public let code: UInt16
    public let flags: UInt64

    public init(code: UInt16, flags: UInt64 = 0) {
        self.code = code
        self.flags = flags
    }
}

/// Maps characters to virtual key codes and required modifier flags for the
/// user's current keyboard layout. Virtual key codes are positions, not
/// letters: on AZERTY, code 0 is "q", so `press cmd+a` must not send code 0
/// blindly (that would be cmd+q). On ISO layouts punctuation like "=", "/",
/// "[" and "`" needs Shift or Option on main keyboard keys.
///
/// Carbon's input source functions must run on the main thread, so the table
/// is built there (`warmUp()`, and again whenever the selected input source
/// changes) and read lock-protected from the input queue. Until it is built,
/// lookups fall back to the ANSI codes in `Keys`.
public final class KeyboardLayout: Sendable {
    public static let shared = KeyboardLayout()

    private struct State {
        var table: [String: KeyStroke] = [:]
        var layoutID = ""
        var warmed = false
        var observing = false
    }

    private let state = Mutex(State())

    /// A layout whose table is given (tests); it never reads the system layout.
    public init(table: [String: KeyStroke]) {
        state.withLock {
            $0.table = table
            $0.warmed = true
            $0.observing = true
        }
    }

    private init() {}

    /// Builds the table on the main thread if it is not built yet, and starts
    /// following input source changes.
    public func warmUp() async {
        if state.withLock({ $0.warmed }) { return }
        await MainActor.run { self.refreshOnMain() }
    }

    /// The stroke that types `char` on the current layout, or nil when no
    /// single key does.
    public func stroke(for char: String) -> KeyStroke? {
        state.withLock { $0.table[char.lowercased()] }
    }

    /// A key name of a command: single characters go through the layout;
    /// named keys (return, tab, arrows, F-keys, modifiers) keep fixed codes.
    /// A character the layout cannot type falls back to its ANSI position.
    public func resolve(_ key: String) -> KeyStroke? {
        if key.count == 1, let s = stroke(for: key) { return s }
        return Keys.code(key).map { KeyStroke(code: $0) }
    }

    public var currentLayoutID: String { state.withLock { $0.layoutID } }

    @MainActor
    private func refreshOnMain() {
        let startObserving = state.withLock { s -> Bool in
            defer { s.observing = true }
            return !s.observing
        }
        if startObserving {
            let name = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
            DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.reload() }
            }
        }
        reload()
    }

    @MainActor
    private func reload() {
        let kbdType = UInt32(LMGetKbdType())
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else {
            state.withLock {
                $0.table = [:]
                $0.layoutID = ""
                $0.warmed = true
            }
            return
        }
        let id =
            TISGetInputSourceProperty(source, kTISPropertyInputSourceID).map {
                Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String
            } ?? ""
        var next = Self.table(for: source, kbdType: kbdType)
        // Non-Latin layouts: merge the ASCII-capable layout so Latin
        // shortcuts like cmd+c still resolve.
        if let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue() {
            for (k, v) in Self.table(for: ascii, kbdType: kbdType) where next[k] == nil { next[k] = v }
        }
        state.withLock {
            $0.table = next
            $0.layoutID = id
            $0.warmed = true
        }
    }

    /// Scans main keyboard keys across the plain, Shift, Option and
    /// Shift+Option layers before keypad codes, so keypad keys never shadow
    /// shifted punctuation (KeypadEquals vs Shift+0 on ISO layouts).
    /// `probe(code, carbonModifiers)` is the character a key types, if one.
    static func buildTable(probe: (UInt16, UInt32) -> String?) -> [String: KeyStroke] {
        let shiftMod = UInt32((shiftKey >> 8) & 0xff)
        let optionMod = UInt32((optionKey >> 8) & 0xff)
        let shiftFlag = Keys.flags(for: ["shift"])
        let optionFlag = Keys.flags(for: ["option"])
        let layers: [(ucMod: UInt32, cgFlags: UInt64)] = [
            (0, 0), (shiftMod, shiftFlag), (optionMod, optionFlag), (shiftMod | optionMod, shiftFlag | optionFlag),
        ]
        let mainCodes: [UInt16] = Array(0...50) + [93, 94]
        let auxCodes: [UInt16] = Array(65..<128)
        var out: [String: KeyStroke] = [:]
        for codes in [mainCodes, auxCodes] {
            for layer in layers {
                for code in codes {
                    guard let s = probe(code, layer.ucMod)?.lowercased(), s.count == 1,
                        let u = s.unicodeScalars.first, u.value >= 0x20, out[s] == nil
                    else { continue }
                    out[s] = KeyStroke(code: code, flags: layer.cgFlags)
                }
            }
        }
        return out
    }

    @MainActor
    static func table(for source: TISInputSource, kbdType: UInt32) -> [String: KeyStroke] {
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return [:] }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> [String: KeyStroke] in
            guard let layout = buf.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return [:] }
            return buildTable { code, ucMod in
                var dead: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var len = 0
                let err = UCKeyTranslate(
                    layout, code, UInt16(kUCKeyActionDown), ucMod, kbdType,
                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, chars.count, &len, &chars)
                guard err == noErr, len == 1 else { return nil }
                return String(utf16CodeUnits: chars, count: len)
            }
        }
    }
}
