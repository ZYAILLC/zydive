import AppCore
import Foundation
import Providers

/// The coordinate space calibration settles on for a model.
public enum CalibratedSpace: String, Sendable, Codable, Hashable {
    case pixels
    case norm1000
    /// Neither reading is close enough: coordinates are not used, the model
    /// acts on elements by `#N` only.
    case namesOnly = "names_only"

    /// The space the task loop uses for this model. Names-only models still
    /// get pixel wording; their coordinate lines are what calibration found
    /// unreliable.
    public var coordinates: CoordinateSpace { self == .norm1000 ? .norm1000 : .pixels }
}

/// One button's answer.
public struct ButtonAnswer: Sendable, Codable, Hashable {
    public let button: Int
    /// The point as the model wrote it; nil when it gave none for this button.
    public let x: Double?
    public let y: Double?
    /// Distance in pixels from the button's centre, reading the point as pixels.
    public let pixelError: Double?
    /// The same, reading the point on the 0–1000 grid.
    public let normError: Double?
}

/// What calibration found.
public struct CalibrationResult: Sendable, Codable, Hashable {
    public let answers: [ButtonAnswer]
    /// Median error over the nine buttons (a missing answer counts as
    /// infinitely far); nil when more than half the buttons got no answer.
    public let pixelMedian: Double?
    public let normMedian: Double?
    public let space: CalibratedSpace
    /// Buttons with an answer.
    public let answered: Int
    /// The request was sent and read; false when the model failed.
    public let completed: Bool
    /// Why the model failed (fixed English), when it did.
    public let failure: String?
    /// Seconds from the request to its end.
    public let seconds: Double?
}

/// Calibration: the model is shown the built-in picture and asked to click
/// buttons 1 to 9 in order, in one request. Each answer is scored twice,
/// as pixels and as the 0–1000 grid; the smaller median error decides. When
/// both medians are over 24 pixels the model is marked names-only.
public enum Calibration {
    /// Largest median error that still counts as usable.
    public static let threshold = 24.0

    /// The system prompt (English, like every prompt). It does not say which
    /// coordinate space to use: calibration finds out what the model does.
    public static let instructions = """
        You operate a computer by writing command lines.
        The attached screenshot shows 9 blue buttons, each labelled with a number from 1 to 9.
        Reply with exactly 9 lines, one per button, in order from button 1 to button 9.
        Each line must be: click X Y
        where X Y is the centre of that button. Write nothing else.
        """

    public static let context = "Click buttons 1, 2, 3, 4, 5, 6, 7, 8 and 9, in that order."

    /// The one calibration request; nil if the picture could not be drawn.
    public static func request() -> PlanRequest? {
        guard let frame = CalibrationImage.frame() else { return nil }
        return PlanRequest(instructions: instructions, context: context, frame: frame, table: nil, userLanguage: "en")
    }

    /// The points of the first nine `click X Y` lines of a reply, in order;
    /// fewer when the reply has fewer.
    public static func points(in reply: String) -> [(x: Double, y: Double)] {
        var out: [(x: Double, y: Double)] = []
        for raw in reply.split(whereSeparator: \.isNewline) {
            guard out.count < CalibrationImage.centers.count else { break }
            let line = String(raw)
            let ns = line as NSString
            guard let m = clickPattern.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
                let x = Double(ns.substring(with: m.range(at: 1))), let y = Double(ns.substring(with: m.range(at: 2)))
            else { continue }
            out.append((x, y))
        }
        return out
    }

    private static let clickPattern = try! NSRegularExpression(
        pattern: #"\bclick\b\s*\(?\s*(-?\d+(?:\.\d+)?)\s*[,\s]\s*(-?\d+(?:\.\d+)?)"#, options: [.caseInsensitive])

    /// Scores the points the model gave (point `i` for button `i + 1`).
    public static func score(
        _ points: [(x: Double, y: Double)], completed: Bool = true, failure: String? = nil, seconds: Double? = nil
    ) -> CalibrationResult {
        let w = Double(CalibrationImage.width)
        let h = Double(CalibrationImage.height)
        var answers: [ButtonAnswer] = []
        for (i, c) in CalibrationImage.centers.enumerated() {
            guard i < points.count else {
                answers.append(ButtonAnswer(button: i + 1, x: nil, y: nil, pixelError: nil, normError: nil))
                continue
            }
            let p = points[i]
            let pixel = distance(p.x, p.y, Double(c.x), Double(c.y))
            let norm = distance(p.x * w / 1000, p.y * h / 1000, Double(c.x), Double(c.y))
            answers.append(ButtonAnswer(button: i + 1, x: p.x, y: p.y, pixelError: pixel, normError: norm))
        }
        let pixelMedian = median(answers.map { $0.pixelError ?? .infinity })
        let normMedian = median(answers.map { $0.normError ?? .infinity })
        let space: CalibratedSpace
        if pixelMedian <= threshold || normMedian <= threshold {
            space = pixelMedian <= normMedian ? .pixels : .norm1000
        } else {
            space = .namesOnly
        }
        return CalibrationResult(
            answers: answers, pixelMedian: pixelMedian.isFinite ? pixelMedian : nil,
            normMedian: normMedian.isFinite ? normMedian : nil, space: space,
            answered: min(points.count, CalibrationImage.centers.count), completed: completed, failure: failure,
            seconds: seconds)
    }

    /// Sends the request to `planner` and scores the reply. A model that
    /// fails or times out is names-only.
    public static func run(_ planner: any Planner, clock: any SessionClock, timeout: Double = 60) async -> CalibrationResult {
        guard let request = request() else { return score([], completed: false, failure: "picture_not_drawn") }
        let started = clock.now()
        let outcome = await Deadline.race(timeout, clock: clock) { () async -> Result<String, any Error> in
            var text = ""
            do {
                for try await event in planner.stream(request) {
                    if case .text(let piece) = event { text += piece }
                }
                return .success(text)
            } catch {
                return .failure(error)
            }
        }
        let seconds = clock.now() - started
        switch outcome {
        case .some(.success(let text)):
            return score(points(in: text), seconds: seconds)
        case .some(.failure(let error)):
            return score([], completed: false, failure: "model_error: \(Self.name(of: error))", seconds: seconds)
        case .none:
            return score([], completed: false, failure: "timed_out", seconds: seconds)
        }
    }

    static func distance(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> Double {
        ((x1 - x2) * (x1 - x2) + (y1 - y2) * (y1 - y2)).squareRoot()
    }

    static func median(_ values: [Double]) -> Double {
        let s = values.sorted()
        guard !s.isEmpty else { return .infinity }
        let mid = s.count / 2
        return s.count % 2 == 1 ? s[mid] : (s[mid - 1] + s[mid]) / 2
    }

    /// The error's type, and for a ChatGPT plan error its reason, status
    /// and code (machine words, no account details).
    static func name(of error: any Error) -> String {
        guard let chat = error as? ChatGPTError else { return "\(type(of: error))" }
        return ["ChatGPTError", chat.reason.rawValue, chat.status.map(String.init), chat.code, chat.param]
            .compactMap { $0 }.joined(separator: " ")
    }
}
