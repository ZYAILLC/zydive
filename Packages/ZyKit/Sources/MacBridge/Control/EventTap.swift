import CoreGraphics
import Foundation
import Synchronization

/// A running event tap, as `UserInputTap` controls it.
public protocol EventTapHandle: AnyObject, Sendable {
    /// False after the system disabled the tap (it was too slow, or secure
    /// input turned it off) until it is enabled again.
    var isEnabled: Bool { get }
    func setEnabled(_ on: Bool)
    /// Removes the tap for good.
    func invalidate()
}

/// Creates listen-only event taps. The real one is `QuartzEventTaps`; tests
/// use a fake that never touches the system.
public protocol EventTapMaking: Sendable {
    /// A tap that only observes `mask` (it can never change or drop an
    /// event) and calls `handler` for each event, plus the "tap disabled"
    /// notices. Nil when the system refuses (no Accessibility or Input
    /// Monitoring permission).
    func makeListenOnlyTap(mask: CGEventMask, handler: @escaping @Sendable (CGEventType, CGEvent) -> Void)
        -> (any EventTapHandle)?
}

/// Listen-only Quartz event taps at the session level, each on its own
/// thread with its own run loop, so a busy main thread never delays the
/// stop keys.
public struct QuartzEventTaps: EventTapMaking {
    public init() {}

    public func makeListenOnlyTap(mask: CGEventMask, handler: @escaping @Sendable (CGEventType, CGEvent) -> Void)
        -> (any EventTapHandle)?
    {
        let tap = QuartzEventTap(handler: handler)
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            tap.run(mask: mask, ready: ready)
        }
        thread.name = "user-input-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        return tap.created ? tap : nil
    }
}

/// One Quartz tap and the run loop it lives on.
final class QuartzEventTap: EventTapHandle, @unchecked Sendable {
    // @unchecked: the CF objects are only touched under `lock`, and the
    // handler is immutable.
    let handler: @Sendable (CGEventType, CGEvent) -> Void
    private let lock = NSLock()
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var runLoop: CFRunLoop?
    private var made = false

    init(handler: @escaping @Sendable (CGEventType, CGEvent) -> Void) {
        self.handler = handler
    }

    var created: Bool { lock.withLock { made } }

    /// Runs on the tap's own thread until `invalidate()`.
    func run(mask: CGEventMask, ready: DispatchSemaphore) {
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard
            let port = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask,
                callback: quartzTapCallback, userInfo: me)
        else {
            ready.signal()
            return
        }
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        let loop = CFRunLoopGetCurrent()
        CFRunLoopAddSource(loop, source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        lock.withLock {
            self.port = port
            self.source = source
            self.runLoop = loop
            self.made = true
        }
        ready.signal()
        // Keeps `self` alive (this closure owns it) while the tap can call back.
        withExtendedLifetime(self) { CFRunLoopRun() }
    }

    var isEnabled: Bool {
        lock.withLock { port.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }
    }

    func setEnabled(_ on: Bool) {
        lock.withLock {
            if let port { CGEvent.tapEnable(tap: port, enable: on) }
        }
    }

    func invalidate() {
        lock.withLock {
            if let port {
                CGEvent.tapEnable(tap: port, enable: false)
                CFMachPortInvalidate(port)
            }
            if let source, let runLoop { CFRunLoopRemoveSource(runLoop, source, .commonModes) }
            if let runLoop { CFRunLoopStop(runLoop) }
            port = nil
            source = nil
            runLoop = nil
        }
    }
}

private func quartzTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let refcon {
        Unmanaged<QuartzEventTap>.fromOpaque(refcon).takeUnretainedValue().handler(type, event)
    }
    // Listen-only: the event always goes on unchanged.
    return Unmanaged.passUnretained(event)
}
