import Foundation
import Testing

@testable import AppCore

/// The budget from releasing the talk key to the first action is 0.3 s; the
/// matching part must be a small slice of it, also with a full app list.
@Suite struct InstantTimingTests {
    static let phrases = [
        "scroll down", "Scroll down a full page", "Another page, please", "open Safari", "open the Downloads folder",
        "press command shift t", "type hello world", "go back", "Reload the page", "undo", "click",
        "find the cheapest flight to Lisbon", "open settings and turn on dark mode", "type a reply to Anna",
        "打开微信", "请帮我打开备忘录吧。", "打开下载文件夹", "打开 github.com", "打开 Saffari", "向下滚动一点",
        "往下翻两页", "再来一次", "刷新", "在页面里查找", "撤销", "放大", "双击", "停下", "打开设置并关掉蓝牙",
        "输入给小王的回复", "打开不存在的应用", "向下滚动到底部", "下一页",
    ]

    /// A catalog the size of a well-stocked Mac: 400 apps with two names each.
    static let bigCatalog: AppCatalog = {
        var apps = (0..<400).map { i in
            InstalledApp(name: "Sample App \(i)", otherNames: ["示例应用\(i)"], bundleID: "org.example.app\(i)")
        }
        apps += [InstalledApp(name: "Safari"), InstalledApp(name: "WeChat", otherNames: ["微信"]),
            InstalledApp(name: "Notes", otherNames: ["备忘录"])]
        return AppCatalog(apps: apps)
    }()

    /// CPU time of the calling thread. The other suites run in parallel, so wall
    /// time would also count the moments this thread waits for a core; CPU time
    /// counts only the matching work itself.
    static func cpuNanos() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

    @Test func matchingIsFarUnderTheBudget() {
        let context = InstantContext(
            lastScroll: LastScroll(at: 0, dx: 0, dy: 360), now: 1, app: InstantApp(name: "Safari"),
            resolver: Self.bigCatalog)
        // Warm up: patterns compile on first use. That cost is measured too.
        let first = Self.cpuNanos()
        for p in Self.phrases { _ = Instant.match(p, context: context) }
        let warmup = Double(Self.cpuNanos() - first) / 1e6

        var samples: [Double] = []
        for _ in 0..<20 {
            for p in Self.phrases {
                let t0 = Self.cpuNanos()
                let intent = Instant.match(p, context: context)
                if let intent { _ = try? Instant.plan(intent, width: 1280, height: 800, pointer: (10, 10)) }
                samples.append(Double(Self.cpuNanos() - t0) / 1e6)
            }
        }
        samples.sort()
        let median = samples[samples.count / 2]
        let p99 = samples[Int(Double(samples.count) * 0.99)]
        let worst = samples.last!
        print(
            String(
                format: "instant match+plan (thread CPU time): median %.3f ms, p99 %.3f ms, max %.3f ms over %d calls; first pass over %d phrases %.1f ms",
                median, p99, worst, samples.count, Self.phrases.count, warmup))
        #expect(median < 2, "median \(median) ms")
        #expect(worst < 30, "max \(worst) ms")
        #expect(warmup < 300, "first pass \(warmup) ms")
    }
}
