import AppCore
import AppKit

/// ⌘Return answers "yes" to the confirmation on the island, without the
/// island taking the keyboard.
///
/// It is a system hot key (`RegisterEventHotKey`) registered only while a
/// confirmation waits and removed as soon as it is answered, withdrawn or
/// timed out. While registered, ⌘Return goes to the island and never to
/// the app in front; the rest of the time that app gets ⌘Return as usual.
@MainActor
public final class ConfirmShortcut {
    public static let shortcut = Shortcut(keyCode: 36, modifiers: [.cmd])  // ⌘Return

    private let registrar: any HotKeyRegistering
    private let id: UInt32
    private var action: (() -> Void)?

    /// `id` must not collide with the other shortcuts on `registrar`.
    public init(registrar: any HotKeyRegistering, id: UInt32 = 0x0C0F) {
        self.registrar = registrar
        self.id = id
    }

    public var isArmed: Bool { action != nil }

    /// Registers ⌘Return; `onConfirm` runs once on its first press, after
    /// which the shortcut is removed again. Returns how registering went
    /// (another app may hold ⌘Return; the buttons still work then).
    @discardableResult
    public func arm(_ onConfirm: @escaping () -> Void) -> HotKeyStatus {
        disarm()
        registrar.onEvent = { [weak self] id, pressed in self?.hotKey(id: id, pressed: pressed) }
        let status = registrar.register(Self.shortcut, id: id)
        if status == .registered { action = onConfirm }
        return status
    }

    /// Removes the shortcut (answered, withdrawn, timed out, task over).
    public func disarm() {
        guard action != nil else { return }
        action = nil
        registrar.unregister(id: id)
    }

    private func hotKey(id: UInt32, pressed: Bool) {
        guard id == self.id, pressed, let run = action else { return }
        disarm()
        run()
    }
}

/// Shares one `HotKeyRegistering` among several users, each seeing only
/// the shortcuts it registered. Carbon delivers every hot key of the app to
/// the one handler that claims it, so the island's ⌘Return and the app's
/// other shortcuts must go through the same registrar.
@MainActor
public final class HotKeyHub {
    private let base: any HotKeyRegistering
    private var channels: [UInt32: Channel] = [:]

    public init(base: any HotKeyRegistering) {
        self.base = base
        base.onEvent = { [weak self] id, pressed in
            guard let self, let channel = self.channels[id] else { return }
            channel.onEvent?(id, pressed)
        }
    }

    /// A registrar for one user. Ids must be distinct across channels.
    public func channel() -> any HotKeyRegistering { Channel(hub: self) }

    fileprivate func register(_ s: Shortcut, id: UInt32, for channel: Channel) -> HotKeyStatus {
        let status = base.register(s, id: id)
        if status == .registered { channels[id] = channel }
        return status
    }

    fileprivate func unregister(id: UInt32) {
        channels[id] = nil
        base.unregister(id: id)
    }

    fileprivate final class Channel: HotKeyRegistering {
        var onEvent: ((UInt32, Bool) -> Void)?
        private weak var hub: HotKeyHub?

        init(hub: HotKeyHub) { self.hub = hub }

        func register(_ s: Shortcut, id: UInt32) -> HotKeyStatus {
            hub?.register(s, id: id, for: self) ?? .failed(-1)
        }

        func unregister(id: UInt32) { hub?.unregister(id: id) }
    }
}
