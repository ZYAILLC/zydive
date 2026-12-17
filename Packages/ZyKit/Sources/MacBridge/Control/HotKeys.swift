// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import Carbon
import Foundation

/// The result of registering one global shortcut.
public enum HotKeyStatus: Equatable, Sendable {
    case registered
    /// Another app already registered the same keys.
    case taken
    case failed(Int32)
}

/// Registers global shortcuts with press and release. The real one is
/// `CarbonHotKeys` (`RegisterEventHotKey`, which needs no permission and
/// does not see other keys); tests use a fake.
@MainActor
public protocol HotKeyRegistering: AnyObject {
    /// Called on the main thread with the id and true for press, false for release.
    var onEvent: ((UInt32, Bool) -> Void)? { get set }
    func register(_ s: Shortcut, id: UInt32) -> HotKeyStatus
    func unregister(id: UInt32)
}

/// Global shortcuts through Carbon's `RegisterEventHotKey` on the
/// application event target (main thread).
@MainActor
public final class CarbonHotKeys: HotKeyRegistering {
    public var onEvent: ((UInt32, Bool) -> Void)?
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var handler: EventHandlerRef?
    /// Our signature in `EventHotKeyID` (four characters).
    nonisolated static let signature: OSType = 0x5A79_4476

    public init() {}

    public func register(_ s: Shortcut, id: UInt32) -> HotKeyStatus {
        installHandler()
        unregister(id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(s.keyCode), s.carbonModifiers, EventHotKeyID(signature: Self.signature, id: id),
            GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let ref {
            refs[id] = ref
            return .registered
        }
        return status == OSStatus(eventHotKeyExistsErr) ? .taken : .failed(status)
    }

    public func unregister(id: UInt32) {
        if let ref = refs.removeValue(forKey: id) { UnregisterEventHotKey(ref) }
    }

    public func unregisterAll() {
        for id in Array(refs.keys) { unregister(id: id) }
    }

    /// The handler holds an unretained pointer to this object: remove it
    /// with the shortcuts when the object goes away.
    isolated deinit {
        unregisterAll()
        if let handler { RemoveEventHandler(handler) }
    }

    func deliver(id: UInt32, pressed: Bool) { onEvent?(id, pressed) }

    private func installHandler() {
        guard handler == nil else { return }
        var types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), carbonHotKeyHandler, 2, &types, me, &handler)
    }
}

private func carbonHotKeyHandler(_: EventHandlerCallRef?, event: EventRef?, data: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let data else { return OSStatus(eventNotHandledErr) }
    var hid = EventHotKeyID()
    let got = GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
        MemoryLayout<EventHotKeyID>.size, nil, &hid)
    guard got == noErr, hid.signature == CarbonHotKeys.signature else { return OSStatus(eventNotHandledErr) }
    let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
    let id = hid.id
    let address = UInt(bitPattern: data)
    // The application event target calls back on the main thread.
    MainActor.assumeIsolated {
        guard let me = UnsafeMutableRawPointer(bitPattern: address) else { return }
        Unmanaged<CarbonHotKeys>.fromOpaque(me).takeUnretainedValue().deliver(id: id, pressed: pressed)
    }
    return noErr
}

/// Registers this app's shortcuts and routes them.
///
/// - Talk follows `TalkShortcutChoice`: ⌃Space, or ⌃⇧Space where macOS uses
///   ⌃Space to switch input sources. If ⌃Space is still taken when
///   registering (another app has it), talk moves to ⌃⇧Space the same way.
///   Either move is reported once as a `ShortcutNotice`.
/// - Talk presses go through `TalkKeyGesture` (hold to talk, tap to toggle).
/// - Every registered shortcut is told to the event monitor, so pressing it
///   never counts as the user taking over.
@MainActor
public final class ShortcutBinder {
    public struct Report: Equatable, Sendable {
        /// What is registered now, by action.
        public var active: [ShortcutAction: Shortcut] = [:]
        /// What to tell the user (moved talk shortcut, a shortcut another app holds).
        public var notices: [ShortcutNotice] = []
        /// The talk shortcut to save in the settings, when it moved.
        public var saveTalk: Shortcut?
        /// Remember that the talk move was announced.
        public var markTalkMoved = false
    }

    public enum Event: Equatable, Sendable {
        case talk(TalkKeyGesture.Output)
        case openBox
        case stop
        case live
    }

    private let registrar: any HotKeyRegistering
    private let clock: any SessionClock
    private let monitor: UserInputTap?
    private let onEvent: (Event) -> Void
    private var active: [ShortcutAction: Shortcut] = [:]
    private var gesture = TalkKeyGesture()

    public init(
        registrar: any HotKeyRegistering, clock: any SessionClock, monitor: UserInputTap?,
        onEvent: @escaping (Event) -> Void
    ) {
        self.registrar = registrar
        self.clock = clock
        self.monitor = monitor
        self.onEvent = onEvent
        registrar.onEvent = { [weak self] id, pressed in self?.hotKey(id: id, pressed: pressed) }
    }

    static func id(_ a: ShortcutAction) -> UInt32 {
        UInt32(ShortcutAction.allCases.firstIndex(of: a)! + 1)
    }

    /// Registers `settings` (replacing what was registered before).
    public func apply(_ settings: ShortcutSettings, talkMovedBefore: Bool, system: SystemShortcutState) -> Report {
        for a in ShortcutAction.allCases { registrar.unregister(id: Self.id(a)) }
        active = [:]
        gesture.reset()
        var report = Report()

        let choice = TalkShortcutChoice.resolve(saved: settings.talk, movedBefore: talkMovedBefore, system: system)
        report.saveTalk = choice.save
        report.markTalkMoved = choice.markMoved
        if let n = choice.notice { report.notices.append(n) }

        var wanted = settings
        wanted.talk = choice.talk
        for action in ShortcutAction.allCases {
            guard let s = wanted[action] else { continue }
            var status = registrar.register(s, id: Self.id(action))
            var shortcut = s
            if action == .talk, status == .taken, s == Shortcut.defaultTalk, settings.talk == nil || !talkMovedBefore {
                // Another app holds ⌃Space: the same move as for macOS (a
                // ⌃Space the user picked again after a move is left alone).
                let fallback = SystemShortcuts.fallbackTalk
                status = registrar.register(fallback, id: Self.id(action))
                if status == .registered {
                    shortcut = fallback
                    if settings.talk != nil { report.saveTalk = fallback }
                    if !talkMovedBefore {
                        report.markTalkMoved = true
                        report.notices.append(.talkMoved(from: s, to: fallback))
                    }
                }
            }
            switch status {
            case .registered: active[action] = shortcut
            case .taken: report.notices.append(.taken(action, shortcut))
            case .failed: report.notices.append(.failed(action, shortcut))
            }
        }
        report.active = active
        monitor?.setOwnShortcuts(Set(active.values))
        return report
    }

    public func unregisterAll() {
        for a in ShortcutAction.allCases { registrar.unregister(id: Self.id(a)) }
        active = [:]
        monitor?.setOwnShortcuts([])
    }

    /// Talking ended some other way (stop, error).
    public func resetTalk() { gesture.reset() }

    private func hotKey(id: UInt32, pressed: Bool) {
        guard let action = ShortcutAction.allCases.first(where: { Self.id($0) == id }), let s = active[action] else {
            return
        }
        if pressed { monitor?.ownShortcutPressed(s) } else { monitor?.ownShortcutReleased(s) }
        let now = clock.now()
        switch action {
        case .talk:
            let out = pressed ? gesture.pressed(at: now) : gesture.released(at: now)
            if let out { onEvent(.talk(out)) }
        case .openBox:
            if pressed { onEvent(.openBox) }
        case .stop:
            if pressed { onEvent(.stop) }
        case .live:
            if pressed { onEvent(.live) }
        }
    }
}
