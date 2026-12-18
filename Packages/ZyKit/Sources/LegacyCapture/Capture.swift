// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import AppKit
import CoreImage
import CoreMedia
import Foundation
import ImageIO
@preconcurrency import ScreenCaptureKit
import UniformTypeIdentifiers

/// One encoded screen frame.
public struct CapturedFrame: Sendable {
    public var jpeg: Data
    public var seq: UInt32
    public var ts: Double
    public var width: Int
    public var height: Int
    /// The screen area this frame shows: the whole display, or (when cropped
    /// to the target app) the app's windows, as a display-like geometry so
    /// `Mapping` works unchanged.
    public var display: DisplayGeometry
    /// Changed region `[x, y, w, h]` in frame pixels; empty for a heartbeat
    /// (same picture as before).
    public var changedRect: [Int]?
    public var cropped = false
    /// Target-app capture: how many of the app's windows the frame shows.
    public var windows: Int?
    /// When ScreenCaptureKit captured the pixels (session clock, at most `ts`);
    /// nil when unknown.
    public var captured: Double?

    public var mapping: Mapping { Mapping(shotW: width, shotH: height, display: display) }
}

/// Where a frame comes from, for the password-field mask.
public enum CaptureMaskScope: Equatable, Sendable {
    /// The whole display; `front` is the frontmost app.
    case screen(front: pid_t?)
    /// Only the shared app.
    case app(pid_t)
}

/// Why the mask cannot clear a frame: the reason the user sees and a line for the local log.
public struct CaptureMaskHold: Hashable, Sendable {
    public var reason: HoldReason
    public var detail: String

    public init(reason: HoldReason, detail: String) {
        self.reason = reason
        self.detail = detail
    }
}

/// What to do with one frame.
public enum CaptureMaskVerdict: Equatable, Sendable {
    /// Black these out (Quartz global points), then send.
    case mask([CGRect])
    /// Send nothing.
    case hold(CaptureMaskHold)
}

/// Why a running capture ended by itself.
public enum CaptureStop: Equatable, Sendable {
    /// ScreenCaptureKit stopped the stream (permission revoked, the user
    /// stopped sharing from the menu bar, the display went away).
    case streamFailed(domain: String, code: Int)
    /// The bound process exited, or its pid now belongs to another process.
    case targetExited
}

/// Why `start()` refused.
public enum CaptureStartError: Error, Equatable, Sendable {
    /// The shared app shows no normal window on screen. Nothing else is captured instead.
    case noCapturableWindow
    /// No display to capture.
    case noDisplay
    /// The shared app is this app itself.
    case ownProcess
    /// The bound process is gone (or its pid was reused).
    case targetGone
    /// `stop()` was called while starting.
    case stopped
}

public struct CaptureOptions: Sendable {
    public var maxFPS: Double = 4
    public var maxEdge: Int = 1280
    public var jpegQuality: Double = 0.7
    /// Send at least one frame this often even when nothing changed (s).
    public var heartbeat: Double = 1.0
    /// The shared app, bound by pid and start time: only its windows are
    /// captured, masked and cropped; nothing at all when it has no window.
    /// nil: the whole display, minus this app's own windows.
    public var app: TargetProcess?
    /// App sharing: mask, crop and bind to the process.
    public var guardsFrames: Bool { app != nil }
    /// How long a just-launched shared app gets to appear on screen.
    public var targetWait: Double = 5
    /// With a shared app, crop frames to the bounding box of its windows
    /// instead of sending the whole display with everything else black.
    /// Fewer pixels to encode and upload, fewer image tokens, and larger
    /// targets for the model to point at. The window mask still applies.
    public var cropToTarget = true
    public var displayID: CGDirectDisplayID = CGMainDisplayID()
    public init() {}
}

/// Continuous ScreenCaptureKit capture of one display, change-gated by
/// SCFrameStatus plus a cheap luma diff, downscaled, JPEG, session-clock
/// timestamped, with strictly increasing sequence numbers.
///
/// Thread safety: set the callbacks and replaceable closures before
/// `start()`. `start()`, `stop()` and `setFrameRate(_:)` may be called from
/// any thread; everything else runs on the private capture queue.
public final class ScreenCapturer: NSObject, SCStreamOutput, SCStreamDelegate {
    public let options: CaptureOptions
    let clock: SessionClock
    let onFrame: (CapturedFrame) -> Void
    /// Diagnostics for the local log (stream errors, region switches, mask holds).
    public var onError: ((String) -> Void)?
    public var onLog: ((String) -> Void)?
    /// The stream ended by itself; no frame follows.
    public var onStop: ((CaptureStop) -> Void)?
    let queue = DispatchQueue(label: "capture.stream")
    var gate = FrameGate()
    public internal(set) var seq: UInt32 = 0
    var lastSent: Double = -1
    let ci = CIContext(options: [.cacheIntermediates: false])
    var display: DisplayGeometry
    public private(set) var framesSeen = 0
    public private(set) var framesSent = 0

    /// Whether the bound process still runs (pid and start time). Fails
    /// closed until the owner installs a real check.
    public var processAlive: (TargetProcess) -> Bool = { _ in false }

    public init(options: CaptureOptions, clock: SessionClock, onFrame: @escaping (CapturedFrame) -> Void) {
        self.options = options
        self.clock = clock
        self.onFrame = onFrame
        self.display = Displays.geometry(for: options.displayID)
        self.fullDisplay = display
        self._frameRate = options.maxFPS
    }

    public static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    /// The target's SCRunningApplication, matched by pid, when that process
    /// has a normal window on screen (all of its windows are searched).
    static func capturableApp(pid: pid_t, in content: SCShareableContent) -> SCRunningApplication? {
        let wins = content.windows.compactMap { w in
            w.owningApplication.map { CaptureSource.Window(pid: $0.processID, onScreen: w.isOnScreen, layer: w.windowLayer) }
        }
        guard CaptureSource.capturable(pid: pid, windows: wins) else { return nil }
        return content.applications.first { $0.processID == pid }
    }

    public func start() async throws {
        var content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let me = ProcessInfo.processInfo.processIdentifier
        // A just-launched app can take a moment to appear in the shareable
        // content. Wait for it; never fall back to the whole display, or the
        // model would see everything else on screen.
        var targetApp: SCRunningApplication?
        if let target = options.app {
            if target.pid == me { throw CaptureStartError.ownProcess }
            let deadline = Date().addingTimeInterval(options.targetWait)
            while true {
                guard processAlive(target) else { throw CaptureStartError.targetGone }
                targetApp = Self.capturableApp(pid: target.pid, in: content)
                if targetApp != nil || !(Date() < deadline) || stopped { break }
                try await Task.sleep(nanoseconds: 250_000_000)
                content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            }
        }
        if stopped { throw CaptureStartError.stopped }  // stop() during the startup wait
        let scope: ShareScope = options.app.map { .app(bundleID: $0.bundleID ?? "") } ?? .display(id: options.displayID)
        let plan = CaptureSource.choose(scope: scope, appCapturable: targetApp != nil)
        if plan == .refuse { throw CaptureStartError.noCapturableWindow }
        // With a target app, capture the display that holds its windows (it
        // may live on a secondary display): the requested one when a window
        // is there, else the one under its first on-screen window.
        var displayID = options.displayID
        if let app = targetApp {
            let wins = content.windows.filter { $0.owningApplication?.processID == app.processID && $0.isOnScreen && $0.windowLayer == 0 }
            let onRequested = content.displays.first { $0.displayID == displayID }.map { d in
                wins.contains { d.frame.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
            } ?? false
            if !onRequested, let w = wins.first,
               let d = content.displays.first(where: { $0.frame.contains(CGPoint(x: w.frame.midX, y: w.frame.midY)) }) {
                displayID = d.displayID
            }
        }
        guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
            throw CaptureStartError.noDisplay
        }
        fullDisplay = Displays.geometry(for: scDisplay.displayID)
        display = fullDisplay
        let filter: SCContentFilter
        var exclusion: (SCDisplay, ExclusionPlan)?
        switch plan {
        case .targetApp:
            // Bind to this process instance (pid + start time) for the whole
            // capture; a later owner of the same pid is never captured.
            guard let app = targetApp, let id = options.app, processAlive(id) else { throw CaptureStartError.targetGone }
            filter = SCContentFilter(display: scDisplay, including: [app], exceptingWindows: [])
            bound = id
            // Crop only here, to the process matched and bound above.
            if options.cropToTarget {
                targetPID = id.pid
                if let r = Self.appRegion(pid: id.pid, in: fullDisplay) { display = r }
                onLog?("capture region \(Self.describe(display))")
            }
        case .display:
            // Whole display: only without a shared app.
            guard options.app == nil else { throw CaptureStartError.stopped }
            let made = Self.displayFilter(scDisplay, content: content, me: me, excluded: excluded.current)
            filter = made.filter
            exclusion = (scDisplay, made.exclusion)
            followFilterChanges()
        case .refuse:
            throw CaptureStartError.noCapturableWindow  // handled above; never capture on refuse
        }
        let s = SCStream(filter: filter, configuration: configuration(for: display), delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        if stopped { throw CaptureStartError.stopped }
        try await s.startCapture()
        setStream(s)
        lastRegionCheck = clock.now()
        queue.async { [self] in
            snapshotFilter = filter
            if let (d, plan) = exclusion {
                filterDisplay = d
                filterExclusion = plan
                followsFilter = true
            }
            lastCallback = clock.now()
            if !stopped { startWatchdog() }
        }
        if stopped { stop() }  // stop() raced the asynchronous start
    }

    /// Set once by stop() (or when the bound process goes away); no frame is
    /// emitted afterwards.
    private let stopLock = NSLock()
    private var _stopped = false
    private var _stream: SCStream?
    private var _drawObserver: NSObjectProtocol?
    private var _frameRate: Double

    var stopped: Bool {
        stopLock.lock(); defer { stopLock.unlock() }
        return _stopped
    }

    var stream: SCStream? {
        stopLock.lock(); defer { stopLock.unlock() }
        return _stream
    }

    private func setStream(_ s: SCStream?) {
        stopLock.lock(); defer { stopLock.unlock() }
        _stream = s
    }

    /// Frames per second the stream delivers at most.
    var frameRate: Double {
        get { stopLock.lock(); defer { stopLock.unlock() }; return _frameRate }
        set { stopLock.lock(); _frameRate = newValue; stopLock.unlock() }
    }

    var fullDisplay: DisplayGeometry
    var targetPID: pid_t?
    var lastRegionCheck: Double = 0

    func configuration(for area: DisplayGeometry) -> SCStreamConfiguration {
        let cfg = SCStreamConfiguration()
        let (w, h) = Mapping.frameSize(widthPt: area.widthPt, heightPt: area.heightPt, scale: area.scale, maxEdge: options.maxEdge)
        cfg.width = w
        cfg.height = h
        if area != fullDisplay {
            cfg.sourceRect = CGRect(x: area.x - fullDisplay.x, y: area.y - fullDisplay.y, width: area.widthPt, height: area.heightPt)
        }
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, frameRate.rounded())))
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.showsCursor = true
        cfg.queueDepth = 3
        return cfg
    }

    /// Change the stream's frame rate (for example, briefly faster right
    /// after an action so its result shows up sooner). Geometry is unchanged,
    /// so frames keep flowing while the new configuration is applied.
    public func setFrameRate(_ fps: Double) {
        frameRate = max(1, fps)
        queue.async { [self] in
            if regionPending {
                rateDirty = true  // applied once the region switch lands
            } else {
                applyFrameRate()
            }
        }
    }

    var rateDirty = false

    /// Runs on the capture queue.
    func applyFrameRate() {
        rateDirty = false
        guard let s = stream, !stopped else { return }
        s.updateConfiguration(configuration(for: display)) { [weak self] error in
            if let error { self?.onLog?("frame rate change failed: \((error as NSError).code)") }
        }
    }

    /// The crop for `pid`: the bounding box of exactly the windows the mask
    /// keeps (on-screen, layer 0; `windowBounds`), padded and clipped to the
    /// display. Nil when the app shows no such window there.
    ///
    /// It used to take every window of the process in any state and most
    /// layers, so a popup opened by typing, the capture indicator or a window
    /// on another Space could stretch the crop while the mask still blacked
    /// those windows out.
    public static func appRegion(pid: pid_t, in display: DisplayGeometry, pad: Double = 8) -> DisplayGeometry? {
        CaptureSource.cropRegion(windows: windowBounds(pid: pid).map { CaptureSource.Rect(x: $0.x, y: $0.y, w: $0.w, h: $0.h) },
                                 display: display, pad: pad)
    }

    /// Follow the target app's windows (moved, resized, a dialog opened).
    /// Runs on the capture queue at most once a second.
    func refreshRegionIfDue() {
        guard let pid = targetPID, let s = stream, !regionPending, clock.now() - lastRegionCheck >= 1 else { return }
        lastRegionCheck = clock.now()
        // No window to crop to (closed, minimised, screen locked): keep the
        // current crop instead of widening to the whole display. The mask
        // drops frames that show no window anyway.
        guard let next = Self.appRegion(pid: pid, in: fullDisplay), next != display else { return }
        onLog?("capture region \(Self.describe(display)) -> \(Self.describe(next))")
        // Until the new configuration is live, frames are dropped; afterwards
        // only frames captured after the switch (and of the new size) are
        // used, so no frame is masked or mapped with the other geometry.
        regionPending = true
        s.updateConfiguration(configuration(for: next)) { [weak self] error in
            guard let self else { return }
            let applied = mach_absolute_time()
            self.queue.async {
                if error == nil {
                    self.display = next
                    self.regionSince = applied
                    self.gate.reset()
                }
                self.regionPending = false
                if self.rateDirty { self.applyFrameRate() }
            }
        }
    }

    static func describe(_ g: DisplayGeometry) -> String {
        "\(Int(g.x)),\(Int(g.y)) \(Int(g.widthPt))x\(Int(g.heightPt))pt"
    }

    /// Capture-queue state for region switches (see refreshRegionIfDue).
    var regionPending = false
    var regionSince: UInt64 = 0

    /// The geometry `pb` was captured with, or nil when the frame may belong
    /// to a configuration other than the current one.
    func geometry(of pb: CVPixelBuffer, displayTime: UInt64?) -> DisplayGeometry? {
        if regionPending { return nil }
        if let t = displayTime, t < regionSince { return nil }
        let (w, h) = Mapping.frameSize(widthPt: display.widthPt, heightPt: display.heightPt, scale: display.scale, maxEdge: options.maxEdge)
        guard CVPixelBufferGetWidth(pb) == w, CVPixelBufferGetHeight(pb) == h else { return nil }
        return display
    }

    /// The whole display, with this app's own windows left out except the
    /// drawing layer while the model may see its drawings (OwnWindowFilter),
    /// and the never-look apps (`excluded`) left out entirely.
    /// Own windows are left out by the filter only; their sharing type stays
    /// at the default so the user's own screenshots and screen sharing still
    /// show them. `exclusion` says which never-look processes this filter
    /// covers (see `ExclusionPlan`).
    static func displayFilter(_ d: SCDisplay, content: SCShareableContent, me: pid_t,
                              excluded: Set<pid_t>) -> (filter: SCContentFilter, exclusion: ExclusionPlan) {
        let layer = OwnWindows.drawLayer()
        let choice = OwnWindowFilter.choose(includeOwn: false, drawVisible: layer.visible, drawWindows: layer.ids)
        var byApp = false
        if case .excludeApp = choice { byApp = true }
        let plan = ExclusionPlan(excluded: excluded, listed: Set(content.applications.map(\.processID)), byApp: byApp)
        switch choice {
        case .excludeApp(let except):
            let left = content.applications.filter { $0.processID == me || plan.apps.contains($0.processID) }
            let keep = content.windows.filter { except.contains($0.windowID) && $0.owningApplication?.processID == me }
            return (SCContentFilter(display: d, excludingApplications: left, exceptingWindows: keep), plan)
        case .excludeWindows(let ids):
            // A window list cannot leave out windows an app opens later: the
            // never-look apps' current windows go too, but the plan covers
            // none of them, so frames hold while one runs.
            let left = content.windows.filter {
                ids.contains($0.windowID) || ($0.owningApplication.map { excluded.contains($0.processID) } ?? false)
            }
            return (SCContentFilter(display: d, excludingWindows: left), plan)
        }
    }

    /// The drawing panels were rebuilt or shown to or hidden from the model,
    /// or the never-look apps changed: rebuild the filter of a running
    /// full-display capture.
    func followFilterChanges() {
        stopLock.lock()
        defer { stopLock.unlock() }
        guard _drawObserver == nil, !_stopped else { return }
        _drawObserver = NotificationCenter.default.addObserver(forName: OwnWindows.drawWindowsChanged, object: nil,
                                                               queue: nil) { [weak self] _ in
            self?.queue.async { self?.rebuildFilter() }
        }
        _excludedObserver = NotificationCenter.default.addObserver(forName: ExcludedProcesses.changed, object: excluded,
                                                                   queue: nil) { [weak self] _ in
            self?.queue.async { self?.rebuildFilter() }
        }
    }

    // MARK: Never-look apps

    /// The never-look processes a whole-display capture must leave out, read
    /// for every frame and whenever it changes. Set before `start()`.
    public var excluded = ExcludedProcesses.shared

    /// Which never-look processes a content filter leaves out. A filter only
    /// knows the apps ScreenCaptureKit listed when it was made: a process it
    /// did not list (just launched, or no window yet) is `unlisted`, and
    /// counts as covered only while it shows no window on screen.
    public struct ExclusionPlan: Equatable, Sendable {
        /// Left out by the filter, with every window they open later.
        public var apps: Set<pid_t>
        /// Not listed when the filter was made.
        public var unlisted: Set<pid_t>

        public init(apps: Set<pid_t> = [], unlisted: Set<pid_t> = []) {
            self.apps = apps
            self.unlisted = unlisted
        }

        /// `byApp`: the filter leaves out whole apps (not a window list).
        init(excluded: Set<pid_t>, listed: Set<pid_t>, byApp: Bool) {
            apps = byApp ? excluded.intersection(listed) : []
            unlisted = excluded.subtracting(listed)
        }

        /// The processes of `wanted` this filter does not leave out, given
        /// which processes show a window on screen now.
        public func missing(_ wanted: Set<pid_t>, onScreen: (Set<pid_t>) -> Set<pid_t>) -> Set<pid_t> {
            var out = wanted.subtracting(apps).subtracting(unlisted)
            let maybe = wanted.intersection(unlisted)
            if !maybe.isEmpty { out.formUnion(onScreen(maybe)) }
            return out
        }
    }

    /// Capture-queue state: what the current filter leaves out, and the
    /// display it was made for.
    var filterExclusion = ExclusionPlan()
    var filterDisplay: SCDisplay?
    var rebuilding = false
    var rebuildAgain = false
    private var _excludedObserver: NSObjectProtocol?

    /// Which of `pids` own a window on screen (any layer), from the window
    /// list. Replaceable in tests.
    lazy var processesOnScreen: (Set<pid_t>) -> Set<pid_t> = { pids in
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return pids }  // cannot tell: assume they do
        var out = Set<pid_t>()
        for w in info {
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t, pids.contains(pid),
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat], (b["Width"] ?? 0) > 1, (b["Height"] ?? 0) > 1
            else { continue }
            out.insert(pid)
        }
        return out
    }

    /// Whole display: why this frame is held because a never-look app is
    /// running and the filter does not leave it out yet. Starts a filter
    /// rebuild unless one is under way. Nil when the filter covers every one
    /// of them.
    func exclusionHold() -> CaptureMaskHold? {
        let wanted = excluded.current
        guard !wanted.isEmpty else { return nil }
        let missing = filterExclusion.missing(wanted, onScreen: processesOnScreen)
        guard !missing.isEmpty else { return nil }
        if !rebuilding { rebuildFilter() }
        return CaptureMaskHold(reason: .excludedAppVisible,
                               detail: "frame held: an app on the never-look list is not left out of the capture yet")
    }

    /// Makes and applies a new filter for the whole display, then calls back
    /// with what it leaves out (nil: failed). Replaceable in tests.
    lazy var applyFilter: (@escaping (ExclusionPlan?) -> Void) -> Void = { [weak self] done in
        guard let self, let s = self.stream, let d = self.filterDisplay else { return done(nil) }
        let wanted = self.excluded.current
        Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            else { return done(nil) }
            let made = Self.displayFilter(d, content: content, me: ProcessInfo.processInfo.processIdentifier, excluded: wanted)
            do {
                try await s.updateContentFilter(made.filter)
                self.queue.async { self.snapshotFilter = made.filter }  // quiet-stream snapshots see the same windows
                done(made.exclusion)
            } catch {
                done(nil)
            }
        }
    }

    /// Whole display only: set once its filter is made, so the draw layer
    /// and the never-look apps can be followed.
    var followsFilter = false

    /// One filter rebuild at a time (capture queue); a request meanwhile runs
    /// another once it lands. Frames captured before the new filter applied
    /// are dropped like frames of an old region.
    func rebuildFilter() {
        guard !stopped, followsFilter else { return }
        if rebuilding {
            rebuildAgain = true
            return
        }
        rebuilding = true
        rebuildAgain = false
        applyFilter { [weak self] exclusion in
            guard let self else { return }
            let applied = mach_absolute_time()
            self.queue.async {
                self.rebuilding = false
                if let exclusion {
                    self.filterExclusion = exclusion
                    self.regionSince = max(self.regionSince, applied)
                }
                if self.rebuildAgain { self.rebuildFilter() }
            }
        }
    }

    public func stop() {
        stopLock.lock()
        _stopped = true
        let o = _drawObserver
        _drawObserver = nil
        let x = _excludedObserver
        _excludedObserver = nil
        let s = _stream
        _stream = nil
        stopLock.unlock()
        if let o { NotificationCenter.default.removeObserver(o) }
        if let x { NotificationCenter.default.removeObserver(x) }
        queue.async { [self] in
            watchdog?.cancel()
            watchdog = nil
        }
        Task { try? await s?.stopCapture() }
    }

    /// The target process instance this capture is bound to (nil without a target app).
    var bound: TargetProcess?

    /// Password fields to black out of every frame: the shared app's when an
    /// app is shared, the whole screen's otherwise. A held verdict sends
    /// nothing. Fails closed (holds every frame) until the owner installs the
    /// real mask.
    public var secureFields: (CaptureMaskScope) -> CaptureMaskVerdict = { _ in
        .hold(CaptureMaskHold(reason: .cannotMask, detail: "frame held: no password-field mask installed"))
    }
    /// Told, before the mask is asked about it, that a frame shows new
    /// pixels (a change, or the first frame of a stream): password-field
    /// checks made before this moment no longer speak for the picture. Also
    /// for frames that end up held. Runs on the capture queue.
    public var contentChanged: () -> Void = {}
    /// The last reason frames were held, so the log says it once per change.
    var lastHold: CaptureMaskHold?
    /// When the current hold began (session clock), and whether it was
    /// reported: after `holdReportAfter` s of holding, `onHold` tells the
    /// owner (reason, since), and again with nil once frames flow.
    var holdSince: Double?
    var holdReported: CaptureMaskHold?
    public var holdReportAfter = 2.0
    public var onHold: ((CaptureMaskHold?, Double) -> Void)?

    /// The fields to mask, or nil when this frame is held. `held`: a hold
    /// decided before the mask is asked (a never-look app not left out yet).
    func maskFields(_ scope: CaptureMaskScope, held: CaptureMaskHold? = nil) -> [CGRect]? {
        switch held.map({ CaptureMaskVerdict.hold($0) }) ?? secureFields(scope) {
        case .mask(let fields):
            if lastHold != nil { onLog?("frames resumed: password fields can be hidden again") }
            lastHold = nil
            if holdReported != nil { onHold?(nil, holdSince ?? 0) }
            holdSince = nil
            holdReported = nil
            return fields
        case .hold(let why):
            let now = clock.now()
            let since = holdSince ?? now
            holdSince = since
            if now - since >= holdReportAfter, holdReported != why {
                holdReported = why
                onHold?(why, since)
            }
            if lastHold != why {
                lastHold = why
                onLog?(why.detail)
            }
            return nil
        }
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        let e = error as NSError
        onError?("capture stopped: \(e.domain) \(e.code)")
        onStop?(.streamFailed(domain: e.domain, code: e.code))
    }

    public func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        lastCallback = clock.now()
        guard sb.isValid, let pb = sb.imageBuffer else { return }
        let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first
        let displayTime = (info?[.displayTime] as? NSNumber)?.uint64Value
        // When these pixels were on screen (an idle frame: nothing changed
        // since), so a frame can be placed after an input that was posted
        // before it even when the frame arrives first.
        let captured = displayTime.flatMap { (clock as? SystemSessionClock)?.at(hostTicks: $0) }
        let status = (info?[.status] as? Int).flatMap { SCFrameStatus(rawValue: $0) }
        process(pb, status: status, displayTime: displayTime, captured: captured)
    }

    // MARK: Quiet streams

    /// When the stream last called back (session clock).
    var lastCallback: Double = -1
    var snapshotPending = false
    var watchdog: DispatchSourceTimer?
    /// The stream's current content filter, for `snapshot`.
    var snapshotFilter: SCContentFilter?
    /// One fresh picture with the stream's own filter and `cfg`, or nil.
    /// Replaceable in tests.
    lazy var snapshot: (SCStreamConfiguration, @escaping (CVPixelBuffer?) -> Void) -> Void = { [weak self] cfg, done in
        guard let filter = self?.snapshotFilter else { return done(nil) }
        SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: cfg) { sb, _ in done(sb?.imageBuffer) }
    }

    /// ScreenCaptureKit can stop calling back on a quiet display (a still
    /// window on a 1x external display sent no idle frames for 8.9 s), and
    /// the heartbeat only runs inside a callback. When neither a callback nor
    /// a frame came for a whole heartbeat, ask once for a fresh screenshot
    /// with the same filter and configuration and handle it like a stream
    /// frame: same geometry check, app binding and password mask. New pixels,
    /// never an old frame with a new time. Runs on the capture queue.
    func quietTick() {
        guard !stopped, !snapshotPending, !regionPending else { return }
        let asked = clock.now()
        guard asked - lastCallback >= options.heartbeat, asked - lastSent >= options.heartbeat else { return }
        snapshotPending = true
        snapshot(configuration(for: display)) { [weak self] pb in
            guard let self else { return }
            self.queue.async {
                self.snapshotPending = false
                // A stream callback since speaks for the screen itself.
                guard let pb, !self.stopped, self.lastCallback < asked else { return }
                // The pixels were taken after `asked`: that is the earliest they can date from.
                self.process(pb, status: nil, displayTime: nil, captured: asked)
            }
        }
    }

    func startWatchdog() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + options.heartbeat, repeating: max(0.1, options.heartbeat / 2))
        t.setEventHandler { [weak self] in self?.quietTick() }
        t.resume()
        watchdog = t
    }

    /// One picture from the stream or a quiet-stream snapshot. `status` nil:
    /// a complete frame.
    func process(_ pb: CVPixelBuffer, status: SCFrameStatus?, displayTime: UInt64?, captured: Double?) {
        refreshRegionIfDue()
        // This frame's own geometry: masking and mapping never use another config's.
        guard let area = geometry(of: pb, displayTime: displayTime) else { return }
        // Only complete frames carry new pixels; idle/blank/suspended do not.
        if let status, status != .complete {
            if status != .idle { return }
            heartbeatIfDue(pb, area: area, captured: captured)
            return
        }
        framesSeen += 1
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        let grid = CVPixelBufferGetBaseAddress(pb).map {
            FrameGate.grid(bytes: $0, width: w, height: h, bytesPerRow: CVPixelBufferGetBytesPerRow(pb))
        }
        CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        guard let grid else { return }
        let changed = gate.feed(grid, width: w, height: h)
        if changed != nil || clock.now() - lastSent >= options.heartbeat {
            // An empty rect marks a heartbeat: same picture, nothing to re-check.
            emit(pb, width: w, height: h, changed: changed ?? [], area: area, captured: captured)
        }
    }

    func heartbeatIfDue(_ pb: CVPixelBuffer, area: DisplayGeometry, captured: Double? = nil) {
        guard clock.now() - lastSent >= options.heartbeat else { return }
        emit(pb, width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb), changed: [], area: area, captured: captured)
    }

    /// The window rectangles of the shared app, for masking. Replaceable in tests.
    lazy var appWindows: (pid_t) -> [(x: Double, y: Double, w: Double, h: Double)] = { Self.windowBounds(pid: $0) }

    func emit(_ pb: CVPixelBuffer, width: Int, height: Int, changed: [Int]?, area: DisplayGeometry, captured: Double? = nil) {
        guard !stopped else { return }
        // Only a heartbeat (an empty change) shows the same picture as before;
        // an unknown change counts as new pixels.
        if changed?.isEmpty != true { contentChanged() }
        let jpeg: Data?
        var windows: Int?
        if options.guardsFrames {
            // App sharing: only while the bound process instance is alive,
            // and only the pixels inside its own window rectangles, whatever
            // the capture filter returned. No window here: send nothing.
            guard let id = bound, boundAlive(id), let fields = maskFields(.app(id.pid)) else { return }
            let image = Self.redacted(CIImage(cvPixelBuffer: pb), fields: fields, width: width, height: height, area: area)
            guard let out = Self.maskedJPEG(image, windows: appWindows(id.pid),
                                            width: width, height: height, area: area, quality: options.jpegQuality, context: ci)
            else { return }
            windows = out.windows
            jpeg = out.jpeg
            // The process may have exited while encoding: drop the frame.
            guard boundAlive(id) else { return }
        } else {
            guard let fields = maskFields(.screen(front: NSWorkspace.shared.frontmostApplication?.processIdentifier),
                                          held: exclusionHold()) else { return }
            let image = Self.redacted(CIImage(cvPixelBuffer: pb), fields: fields, width: width, height: height, area: area)
            jpeg = Self.jpeg(image, quality: options.jpegQuality, context: ci)
        }
        guard let jpeg, !stopped else { return }
        send(jpeg, width: width, height: height, changed: changed, area: area, windows: windows, captured: captured)
    }

    /// True while the bound process still runs under its pid. Once it exits
    /// (or the pid now belongs to another process) capture stops for good:
    /// a relaunch needs an explicit new start.
    func boundAlive(_ id: TargetProcess) -> Bool {
        if processAlive(id) { return true }
        let first = !stopped
        stop()
        if first {
            onError?("capture stopped: the target app exited")
            onStop?(.targetExited)
        }
        return false
    }

    /// On-screen normal windows of one process, Quartz global points.
    public static func windowBounds(pid: pid_t) -> [(x: Double, y: Double, w: Double, h: Double)] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        return info.compactMap { w in
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid, (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
            return (Double(b["X"] ?? 0), Double(b["Y"] ?? 0), Double(b["Width"] ?? 0), Double(b["Height"] ?? 0))
        }
    }

    /// The pure part of emit() for target-app capture: black out everything
    /// outside the app's window rectangles (Quartz points) in a frame showing
    /// `area`, then encode. Nil when no window is in the frame (send nothing).
    static func maskedJPEG(_ img: CIImage, windows: [(x: Double, y: Double, w: Double, h: Double)], width: Int, height: Int,
                           area: DisplayGeometry, quality: Double, context: CIContext) -> (jpeg: Data, windows: Int)? {
        let rects = CaptureSource.maskRects(windows: windows.map { CaptureSource.Rect(x: $0.x, y: $0.y, w: $0.w, h: $0.h) },
                                            mapping: Mapping(shotW: width, shotH: height, display: area))
        guard !rects.isEmpty, let data = jpeg(masked(img, rects: rects, height: height), quality: quality, context: context) else {
            return nil
        }
        return (data, rects.count)
    }

    /// Black out `fields` (Quartz global points) in a frame showing `area`,
    /// rounded outward with a 2 px margin; fields off this frame are ignored.
    static func redacted(_ img: CIImage, fields: [CGRect], width: Int, height: Int, area: DisplayGeometry) -> CIImage {
        guard !fields.isEmpty, area.widthPt > 0, area.heightPt > 0 else { return img }
        let sx = Double(width) / area.widthPt, sy = Double(height) / area.heightPt
        var out = img
        for f in fields where [f.origin.x, f.origin.y, f.size.width, f.size.height].allSatisfy(\.isFinite) && f.size.width > 0 && f.size.height > 0 {
            let top = (Double(f.minY) - area.y) * sy
            let px = CGRect(x: (Double(f.minX) - area.x) * sx, y: Double(height) - top - Double(f.height) * sy,
                            width: Double(f.width) * sx, height: Double(f.height) * sy)  // CI is bottom-left
            let r = px.insetBy(dx: -2, dy: -2).integral.intersection(img.extent)
            if !r.isNull && !r.isEmpty { out = CIImage(color: .black).cropped(to: r).composited(over: out) }
        }
        return out
    }

    /// Black frame with only `rects` (frame pixels, top-left origin) copied in.
    static func masked(_ img: CIImage, rects: [PixelRect], height: Int) -> CIImage {
        var out = CIImage(color: .black).cropped(to: img.extent)
        for r in rects {
            let ci = CGRect(x: r.x, y: height - r.y - r.height, width: r.width, height: r.height)  // CI is bottom-left
            out = img.cropped(to: ci).composited(over: out)
        }
        return out
    }

    func send(_ jpeg: Data, width: Int, height: Int, changed: [Int]?, area: DisplayGeometry, windows: Int?, captured: Double? = nil) {
        seq &+= 1
        let ts = clock.now()
        lastSent = ts
        framesSent += 1
        onFrame(CapturedFrame(jpeg: jpeg, seq: seq, ts: ts, width: width, height: height, display: area, changedRect: changed,
                              cropped: area != fullDisplay, windows: windows, captured: captured))
    }

    static func jpeg(_ pb: CVPixelBuffer, quality: Double, context: CIContext) -> Data? {
        jpeg(CIImage(cvPixelBuffer: pb), quality: quality, context: context)
    }

    static func jpeg(_ img: CIImage, quality: Double, context: CIContext) -> Data? {
        guard let cg = context.createCGImage(img, from: img.extent) else { return nil }
        return jpeg(cg, quality: quality)
    }

    static func jpeg(_ cg: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}

/// `start()`, `stop()` and `setFrameRate(_:)` are safe from any thread; the
/// rest of the state is confined to the capture queue (see the class comment).
extension ScreenCapturer: @unchecked Sendable {}
