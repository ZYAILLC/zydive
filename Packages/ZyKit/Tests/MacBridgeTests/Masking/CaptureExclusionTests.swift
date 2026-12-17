import AppCore
import CoreGraphics
import CoreVideo
import Foundation
@testable import LegacyCapture
import TestSupport
import Testing

/// Whole-display capture and the never-look apps, on synthetic frames: the
/// content filter only knows the apps that ran when it was made, so a
/// never-look app it does not leave out holds every frame until a rebuilt
/// filter does.
@Suite struct CaptureExclusionTests {
    typealias Plan = ScreenCapturer.ExclusionPlan

    /// A whole-display capturer whose filter left out nothing yet. Filter
    /// rebuilds are recorded and answered by the test (`finish`).
    final class Rig: @unchecked Sendable {
        let frames = Box<[CapturedFrame]>([])
        let registry = ExcludedProcesses()
        let capturer: ScreenCapturer
        var pending: [(Plan?) -> Void] = []
        var onScreen: Set<pid_t> = []

        init() {
            capturer = ScreenCapturer(options: CaptureOptions(), clock: ManualClock()) { [frames] in frames.value.append($0) }
            capturer.display = Pixels.area
            capturer.fullDisplay = Pixels.area
            capturer.excluded = registry
            capturer.secureFields = { _ in .mask([]) }
            capturer.followsFilter = true
            capturer.processesOnScreen = { [unowned self] pids in pids.intersection(self.onScreen) }
            capturer.applyFilter = { [unowned self] done in self.pending.append(done) }
        }

        /// One captured picture through the pipeline. True when it was sent.
        @discardableResult
        func frame() throws -> Bool {
            let before = frames.value.count
            capturer.emit(try Pixels.white(), width: 160, height: 120, changed: [], area: Pixels.area)
            return frames.value.count > before
        }

        /// The oldest rebuild lands with `plan`; waits for the capture queue.
        func finish(_ plan: Plan?) {
            pending.removeFirst()(plan)
            capturer.queue.sync {}
        }
    }

    @Test func aPlanCoversTheAppsItLeavesOutAndUnlistedOnesWithoutWindows() {
        let plan = Plan(excluded: [1, 2, 3], listed: [1, 2, 9], byApp: true)
        #expect(plan.apps == [1, 2] && plan.unlisted == [3])
        #expect(plan.missing([1, 2, 3], onScreen: { _ in [] }).isEmpty)
        #expect(plan.missing([1, 2, 3], onScreen: { $0 }) == [3], "an unlisted app that shows a window is not covered")
        #expect(plan.missing([1, 4], onScreen: { _ in [] }) == [4], "an app that launched after the filter was made")
        let windows = Plan(excluded: [1], listed: [1], byApp: false)
        #expect(windows.missing([1], onScreen: { _ in [] }) == [1], "a window list never covers an app")
    }

    /// The password manager starts after the task did: frames are held from
    /// the first frame after it is known, one filter rebuild runs, and frames
    /// flow again once the new filter leaves it out.
    @Test func aNeverLookAppLaunchedLaterHoldsFramesUntilTheFilterLeavesItOut() throws {
        let rig = Rig()
        #expect(try rig.frame())
        rig.registry.insert(80)
        rig.onScreen = [80]
        #expect(try !rig.frame())
        #expect(rig.capturer.lastHold?.reason == .excludedAppVisible)
        #expect(rig.pending.count == 1)
        // More frames while the rebuild runs: still held, no second rebuild.
        #expect(try !rig.frame())
        #expect(rig.pending.count == 1)
        rig.finish(Plan(apps: [80]))
        #expect(try rig.frame())
        #expect(rig.capturer.lastHold == nil)
    }

    /// A rebuild that fails leaves the frames held; the next frame tries again.
    @Test func aFailedRebuildKeepsFramesHeld() throws {
        let rig = Rig()
        rig.registry.insert(80)
        #expect(try !rig.frame())
        rig.finish(nil)
        #expect(try !rig.frame())
        #expect(rig.pending.count == 1, "asked again")
        rig.finish(Plan(apps: [80]))
        #expect(try rig.frame())
    }

    /// A never-look app that had no window when the filter was made is not
    /// listed by ScreenCaptureKit: covered while it shows no window, held
    /// (and the filter rebuilt) as soon as it shows one.
    @Test func anUnlistedAppHoldsOnceItShowsAWindow() throws {
        let rig = Rig()
        rig.capturer.filterExclusion = Plan(unlisted: [80])
        rig.registry.insert(80)
        #expect(try rig.frame())
        rig.onScreen = [80]
        #expect(try !rig.frame())
        #expect(rig.pending.count == 1)
    }

    /// The registry changing (an app launched or the list changed) rebuilds
    /// the running filter at once, without waiting for a frame; a change
    /// meanwhile runs one more rebuild once the first lands.
    @Test func registryChangesRebuildTheFilter() {
        let rig = Rig()
        rig.capturer.followFilterChanges()
        defer { rig.capturer.stop() }
        rig.registry.insert(80)
        rig.capturer.queue.sync {}
        #expect(rig.pending.count == 1)
        rig.registry.insert(81)
        rig.capturer.queue.sync {}
        #expect(rig.pending.count == 1, "one rebuild at a time")
        rig.finish(Plan(apps: [80]))
        #expect(rig.pending.count == 1, "the change meanwhile gets its own rebuild")
        rig.finish(Plan(apps: [80, 81]))
        #expect(rig.capturer.filterExclusion.apps == [80, 81])
    }

    /// Frames ScreenCaptureKit captured before the new filter applied may
    /// still show the app: they are dropped.
    @Test func framesCapturedBeforeTheNewFilterAreDropped() throws {
        let rig = Rig()
        rig.registry.insert(80)
        _ = try rig.frame()
        let before = mach_absolute_time()
        rig.finish(Plan(apps: [80]))
        #expect(rig.capturer.geometry(of: try Pixels.white(), displayTime: before) == nil)
        #expect(rig.capturer.geometry(of: try Pixels.white(), displayTime: mach_absolute_time()) != nil)
    }

    /// Nothing is rebuilt after stop, and app sharing never asks.
    @Test func noRebuildAfterStopOrForAnApp() throws {
        let rig = Rig()
        rig.capturer.stop()
        rig.registry.insert(80)
        rig.capturer.rebuildFilter()
        #expect(rig.pending.isEmpty)
        let app = Rig()
        app.capturer.followsFilter = false
        app.registry.insert(80)
        app.capturer.rebuildFilter()
        #expect(app.pending.isEmpty)
    }
}
