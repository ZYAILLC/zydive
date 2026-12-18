import AppCore
import CoreGraphics
import Foundation
import ImageIO
import TestSupport
import Testing

@testable import Bench

@Suite struct CalibrationTests {
    // MARK: The picture

    /// Pixels (RGBA) of the built-in picture, decoded from its JPEG.
    static func pixels() throws -> (data: [UInt8], width: Int, height: Int) {
        let jpeg = try #require(CalibrationImage.jpeg())
        let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let w = image.width
        let h = image.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard
                let c = CGContext(
                    data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        try #require(ok)
        return (data, w, h)
    }

    @Test func thePictureShowsNineNumberedButtonsWhereTheLayoutSays() throws {
        let p = try Self.pixels()
        #expect(p.width == 1280 && p.height == 800)
        func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let i = (y * p.width + x) * 4
            return (Int(p.data[i]), Int(p.data[i + 1]), Int(p.data[i + 2]))
        }
        func isBlue(_ c: (Int, Int, Int)) -> Bool { c.2 > 180 && c.0 < 90 && c.1 > 80 && c.1 < 150 }
        func isWhite(_ c: (Int, Int, Int)) -> Bool { c.0 > 220 && c.1 > 220 && c.2 > 220 }
        for n in 1...9 {
            let r = CalibrationImage.rect(n)
            // Inside the button, away from the number: button blue.
            #expect(isBlue(rgb(r.x + 8, r.y + 8)), "button \(n) corner")
            // The number is drawn in white near the centre.
            var white = 0
            for y in (r.y + 10)..<(r.y + r.height - 10) {
                for x in (r.x + 40)..<(r.x + r.width - 40) where isWhite(rgb(x, y)) { white += 1 }
            }
            #expect(white > 30, "button \(n) shows its number (\(white) white pixels)")
            // Just outside: the light background.
            #expect(!isBlue(rgb(r.x - 6, r.y - 6)), "outside button \(n)")
        }
    }

    @Test func pixelAndGridReadingsAreFarApartForEveryButton() {
        for (i, c) in CalibrationImage.centers.enumerated() {
            let asGrid = (Double(c.x) * 1280 / 1000, Double(c.y) * 800 / 1000)
            let apart = Calibration.distance(asGrid.0, asGrid.1, Double(c.x), Double(c.y))
            #expect(apart >= 2 * Calibration.threshold, "button \(i + 1): \(apart) px")
        }
    }

    @Test func theRequestCarriesOnlyTheBuiltInPicture() throws {
        let request = try #require(Calibration.request())
        let frame = try #require(request.frame)
        #expect(frame.width == 1280 && frame.height == 800)
        #expect(frame.jpeg == CalibrationImage.jpeg())
        #expect(frame.frontApp == nil)
        #expect(request.table == nil)
        #expect(request.userLanguage == "en")
        // The prompt does not say which coordinate space to use.
        #expect(!request.instructions.localizedCaseInsensitiveContains("pixel"))
        #expect(!request.instructions.contains("1000"))
    }

    // MARK: Reading replies

    @Test func readsClickLinesInTheFormsModelsWrite() {
        let reply = """
            Sure, here are the clicks:
            1. click 180 120
            click(640, 90)
            Click 1100,150
            click 300.5 400
            note "not a click"
            - click  760   360 left
            """
        let points = Calibration.points(in: reply)
        #expect(points.map(\.x) == [180, 640, 1100, 300.5, 760])
        #expect(points.map(\.y) == [120, 90, 150, 400, 360])
    }

    @Test func takesAtMostNineAnswers() {
        let reply = (1...12).map { "click \($0) \($0)" }.joined(separator: "\n")
        #expect(Calibration.points(in: reply).count == 9)
    }

    // MARK: Scoring

    static func exact(_ dx: Double = 0, _ dy: Double = 0) -> [(x: Double, y: Double)] {
        CalibrationImage.centers.map { (Double($0.x) + dx, Double($0.y) + dy) }
    }

    @Test func pixelAnswersArePixels() {
        let r = Calibration.score(Self.exact(3, -2))
        #expect(r.space == .pixels)
        #expect(abs((r.pixelMedian ?? 0) - 13.0.squareRoot()) < 0.001)
        #expect((r.normMedian ?? 0) > 100)
        #expect(r.answered == 9)
    }

    @Test func gridAnswersAreTheGrid() {
        let grid = CalibrationImage.centers.map { (Double($0.x) * 1000 / 1280, Double($0.y) * 1000 / 800) }
        let r = Calibration.score(grid)
        #expect(r.space == .norm1000)
        #expect((r.normMedian ?? 99) < 0.001)
        #expect(r.space.coordinates == .norm1000)
    }

    @Test func farOffAnswersMeanNamesOnly() {
        let r = Calibration.score(Array(repeating: (640.0, 400.0), count: 9))
        #expect(r.space == .namesOnly)
        #expect(r.space.coordinates == .pixels)
    }

    /// The limit is 24 px on the median: 24 is still usable, 25 is not.
    @Test func theLimitIsTwentyFourPixels() {
        #expect(Calibration.score(Self.exact(24, 0)).space == .pixels)
        #expect(Calibration.score(Self.exact(25, 0)).space == .namesOnly)
    }

    /// A missing answer counts as infinitely far: five good answers of nine
    /// still give a usable median, four do not.
    @Test func missingAnswersCountAsMisses() {
        let five = Calibration.score(Array(Self.exact().prefix(5)))
        #expect(five.space == .pixels)
        #expect(five.answers.filter { $0.x == nil }.count == 4)
        let four = Calibration.score(Array(Self.exact().prefix(4)))
        #expect(four.space == .namesOnly)
        #expect(four.pixelMedian == nil)
        #expect(Calibration.score([]).space == .namesOnly)
    }

    // MARK: Running against a model

    @Test(arguments: [
        (FakeCalibrationPlanner.Style.pixels, CalibratedSpace.pixels),
        (.norm1000, .norm1000),
        (.blind, .namesOnly),
    ])
    func runsOneRequestAndScoresTheReply(_ style: FakeCalibrationPlanner.Style, _ expected: CalibratedSpace) async {
        let planner = CountingPlanner(FakeCalibrationPlanner(style))
        let r = await Calibration.run(planner, clock: TestClock())
        #expect(r.space == expected)
        #expect(r.completed)
        #expect(planner.requests.count == 1, "calibration is one request")
        #expect(planner.requests.first?.frame?.jpeg == CalibrationImage.jpeg())
    }

    @Test func aFailingModelIsNamesOnly() async {
        let r = await Calibration.run(FailingPlanner(), clock: TestClock())
        #expect(!r.completed)
        #expect(r.space == .namesOnly)
        #expect(r.failure?.hasPrefix("model_error") == true)
    }

    /// A model that never answers is cut off at the timeout on the session clock.
    @Test func aSilentModelTimesOut() async {
        let clock = TestClock()
        let run = Task { await Calibration.run(StallingPlanner(), clock: clock, timeout: 60) }
        #expect(await clock.waitForSleepers(1))
        clock.advance(by: 60)
        let r = await run.value
        #expect(!r.completed)
        #expect(r.failure == "timed_out")
        #expect(r.space == .namesOnly)
    }
}

// MARK: - Planners for these tests

final class CountingPlanner: Planner, @unchecked Sendable {
    // @unchecked: `requests` is guarded by `lock`.
    let inner: any Planner
    private let lock = NSLock()
    private var seen: [PlanRequest] = []
    var info: ModelInfo { inner.info }

    init(_ inner: any Planner) { self.inner = inner }

    var requests: [PlanRequest] { lock.withLock { seen } }

    func stream(_ request: PlanRequest) -> AsyncThrowingStream<PlanEvent, any Error> {
        lock.withLock { seen.append(request) }
        return inner.stream(request)
    }
}

struct FailingPlanner: Planner {
    struct Down: Error {}
    let info = BenchModels.fakeInfo
    func stream(_ request: PlanRequest) -> AsyncThrowingStream<PlanEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: Down()) }
    }
}

/// Never sends anything and never finishes (it keeps the stream open).
final class StallingPlanner: Planner, @unchecked Sendable {
    // @unchecked: `open` is guarded by `lock`.
    let info = BenchModels.fakeInfo
    private let lock = NSLock()
    private var open: [AsyncThrowingStream<PlanEvent, any Error>.Continuation] = []

    func stream(_ request: PlanRequest) -> AsyncThrowingStream<PlanEvent, any Error> {
        let (stream, continuation) = AsyncThrowingStream<PlanEvent, any Error>.makeStream()
        lock.withLock { open.append(continuation) }
        return stream
    }
}
