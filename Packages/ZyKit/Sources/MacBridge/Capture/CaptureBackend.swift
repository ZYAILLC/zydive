import AppCore
import AppKit
import CoreGraphics
import Foundation
import LegacyCapture
import ScreenCaptureKit
import Synchronization

// MARK: - Password-field mask hook

/// Where a frame comes from, for the password-field mask.
public enum FrameMaskScope: Equatable, Sendable {
    /// The whole display; `front` is the frontmost app.
    case screen(front: pid_t?)
    /// Only the shared app.
    case app(pid_t)
}

/// What to do with one frame before it is encoded.
public enum FrameMaskVerdict: Equatable, Sendable {
    /// Black out these rectangles (Quartz global points), then send.
    case mask([CGRect])
    /// Send nothing. `detail` goes to the local log only.
    case hold(HoldReason, detail: String)
}

/// Decides, for every frame, which password fields to black out or whether
/// to hold the frame. Called on the capture queue, before encoding: a frame
/// is never encoded without a verdict.
public protocol FrameMasker: Sendable {
    /// The next frame shows new pixels (also the first frame of a stream):
    /// what was learned about password fields before now may not match it.
    /// Called on the capture queue before that frame's `verdict`.
    func contentChanged()
    func verdict(_ scope: FrameMaskScope) -> FrameMaskVerdict
}

// MARK: - Backend

/// One capture stream to run: a display, and for app sharing the bound process.
public struct CaptureRequest: Equatable, Sendable {
    /// The display to capture, in Quartz global points.
    public var display: DisplayGeometry
    /// App sharing: only this process's windows, cropped to them, black elsewhere.
    public var app: TargetProcess?
    public var maxFPS: Double
    public var maxEdge: Int
    public var jpegQuality: Double
    /// At least one frame this often, even when nothing changed.
    public var heartbeat: Double

    public init(display: DisplayGeometry, app: TargetProcess?, maxFPS: Double, maxEdge: Int, jpegQuality: Double, heartbeat: Double) {
        self.display = display
        self.app = app
        self.maxFPS = maxFPS
        self.maxEdge = maxEdge
        self.jpegQuality = jpegQuality
        self.heartbeat = heartbeat
    }
}

/// One encoded, masked picture from a backend, before it is numbered.
public struct CapturedImage: Sendable {
    public var jpeg: Data
    public var width: Int
    public var height: Int
    /// The screen area the picture shows (a display, or the crop around the app's windows).
    public var area: DisplayGeometry
    /// Changed region; empty when nothing changed (heartbeat); nil when unknown.
    public var changed: PixelRect?
    public var windows: Int?
    /// `SessionClock` seconds.
    public var capturedAt: Double
    public var frontApp: AppRef?

    public init(jpeg: Data, width: Int, height: Int, area: DisplayGeometry, changed: PixelRect?, windows: Int?,
                capturedAt: Double, frontApp: AppRef?) {
        self.jpeg = jpeg
        self.width = width
        self.height = height
        self.area = area
        self.changed = changed
        self.windows = windows
        self.capturedAt = capturedAt
        self.frontApp = frontApp
    }
}

/// Why a running backend ended by itself.
public enum CaptureBackendStop: Equatable, Sendable {
    /// The bound process exited or its pid now names another process.
    case targetExited
    /// Screen Recording was refused or revoked.
    case permissionRevoked
    /// The stream stopped for another reason (the user stopped sharing, the display went away).
    case streamFailed
}

/// Where a backend delivers its output. The callbacks run on the backend's
/// own queue, in order.
public struct CaptureSink: Sendable {
    public let frame: @Sendable (CapturedImage) -> Void
    /// The password-field mask started (non-nil) or stopped (nil) holding frames.
    public let maskHold: @Sendable (HoldReason?) -> Void
    public let ended: @Sendable (CaptureBackendStop) -> Void

    public init(frame: @escaping @Sendable (CapturedImage) -> Void, maskHold: @escaping @Sendable (HoldReason?) -> Void,
                ended: @escaping @Sendable (CaptureBackendStop) -> Void) {
        self.frame = frame
        self.maskHold = maskHold
        self.ended = ended
    }
}

/// Runs one capture stream. A new backend is made for every start, so a
/// late callback from an old stream can be told apart from the current one.
public protocol CaptureBackend: Sendable {
    /// Starts delivering to `sink`. Throws `CaptureError`.
    func start(sink: CaptureSink) async throws
    /// Stops the stream. A callback already under way may still arrive; the
    /// owner ignores callbacks from a stopped backend.
    func stop() async
    func setFrameRate(_ fps: Double)
}

/// ScreenCaptureKit through the capturer carried over from Freefall.
public final class LiveCaptureBackend: CaptureBackend {
    private let request: CaptureRequest
    private let clock: any SessionClock
    private let masker: any FrameMasker
    private let system: any CaptureSystem
    private let capturer = Mutex<ScreenCapturer?>(nil)

    public init(request: CaptureRequest, clock: any SessionClock, masker: any FrameMasker, system: any CaptureSystem) {
        self.request = request
        self.clock = clock
        self.masker = masker
        self.system = system
    }

    public func start(sink: CaptureSink) async throws {
        var options = CaptureOptions()
        options.maxFPS = request.maxFPS
        options.maxEdge = request.maxEdge
        options.jpegQuality = request.jpegQuality
        options.heartbeat = request.heartbeat
        options.displayID = request.display.id
        options.app = request.app
        let system = self.system
        let masker = self.masker
        let shared = request.app
        let sharedName = shared.flatMap { NSRunningApplication(processIdentifier: $0.pid)?.localizedName }
        let c = ScreenCapturer(options: options, clock: clock) { f in
            let app = Self.reportedApp(shared: shared, front: system.frontApp()) { _ in sharedName }
            sink.frame(Self.image(f, frontApp: app))
        }
        c.processAlive = { system.isAlive($0) }
        c.contentChanged = { masker.contentChanged() }
        c.secureFields = { scope in
            switch masker.verdict(FrameMaskScope(scope)) {
            case .mask(let rects): .mask(rects)
            case .hold(let reason, let detail): .hold(CaptureMaskHold(reason: reason, detail: detail))
            }
        }
        c.onHold = { hold, _ in sink.maskHold(hold?.reason) }
        c.onStop = { stop in
            switch stop {
            case .targetExited:
                sink.ended(.targetExited)
            case .streamFailed(let domain, let code):
                let declined = domain == SCStreamErrorDomain && code == SCStreamError.Code.userDeclined.rawValue
                sink.ended(declined || !system.hasScreenRecordingPermission() ? .permissionRevoked : .streamFailed)
            }
        }
        capturer.withLock { $0 = c }
        do {
            try await c.start()
        } catch let e as CaptureStartError {
            c.stop()
            throw CaptureError(e)
        } catch {
            c.stop()
            throw system.hasScreenRecordingPermission() ? CaptureError.streamFailed : CaptureError.permissionMissing
        }
    }

    public func stop() async {
        let c = capturer.withLock { c -> ScreenCapturer? in
            defer { c = nil }
            return c
        }
        c?.stop()
    }

    public func setFrameRate(_ fps: Double) {
        capturer.withLock { $0 }?.setFrameRate(fps)
    }

    /// The app a frame names as `frontApp`, which the task loop takes as the
    /// app to act on. Sharing one app: always that app, whatever the user
    /// has in front, so the user's own app in front never becomes the
    /// target. Whole screen: the app in front.
    static func reportedApp(shared: TargetProcess?, front: AppRef?, name: (pid_t) -> String?) -> AppRef? {
        guard let shared else { return front }
        if let front, front.pid == shared.pid { return front }
        return AppRef(name: name(shared.pid) ?? "", bundleID: shared.bundleID, pid: shared.pid)
    }

    static func image(_ f: CapturedFrame, frontApp: AppRef?) -> CapturedImage {
        let changed: PixelRect? = f.changedRect.flatMap { r in
            if r.isEmpty { return PixelRect(x: 0, y: 0, width: 0, height: 0) }
            return r.count == 4 ? PixelRect(x: r[0], y: r[1], width: r[2], height: r[3]) : nil
        }
        return CapturedImage(jpeg: f.jpeg, width: f.width, height: f.height, area: f.display, changed: changed,
                             windows: f.windows, capturedAt: min(f.captured ?? f.ts, f.ts), frontApp: frontApp)
    }
}

extension FrameMaskScope {
    init(_ scope: CaptureMaskScope) {
        switch scope {
        case .screen(let front): self = .screen(front: front)
        case .app(let pid): self = .app(pid)
        }
    }
}

extension CaptureError {
    init(_ e: CaptureStartError) {
        switch e {
        case .noCapturableWindow: self = .noCapturableWindow
        case .noDisplay: self = .displayNotFound
        case .ownProcess: self = .ownProcess
        case .targetGone: self = .appNotRunning
        case .stopped: self = .stopped
        }
    }
}
