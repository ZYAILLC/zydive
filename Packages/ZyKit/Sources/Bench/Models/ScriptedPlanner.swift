import AppCore
import Foundation
import Synchronization

/// What a scripted model sees of one request.
public struct ModelTurn: Sendable {
    /// 1 for the first request.
    public let number: Int
    public let request: PlanRequest

    public var table: ElementTable? { request.table }

    /// The listed element with this accessibility identifier (lowest number first).
    public func element(_ identifier: String) -> UIElementInfo? {
        table?.items.values.filter { $0.identifier == identifier }.min { $0.id < $1.id }
    }

    /// Its number in the table (`#N`).
    public func n(_ identifier: String) -> Int? { element(identifier)?.id }

    /// The first listed element whose title or label contains every one of `words`.
    public func named(_ words: [String]) -> UIElementInfo? {
        table?.items.values.sorted { $0.id < $1.id }.first { e in
            let name = [e.title, e.label].compactMap { $0 }.joined(separator: " ")
            return words.allSatisfy { name.contains($0) }
        }
    }
}

/// A model that answers from a script instead of a network.
///
/// Each request goes to the current step: a step that returns text sends it
/// and the script moves on; a step that returns nil (what it needs is not
/// listed yet) sends `wait 300` and is tried again next time. After the last
/// step every reply is `finish`.
public final class ScriptedPlanner: Planner {
    public typealias Step = @Sendable (ModelTurn) -> String?

    public let info: ModelInfo
    private let steps: [Step]
    private let finish: String
    private let state = Mutex<(next: Int, requests: [PlanRequest])>((0, []))

    public init(_ steps: [Step], finish: String = "done \"finished\"", info: ModelInfo = BenchModels.fakeInfo) {
        self.steps = steps
        self.finish = finish
        self.info = info
    }

    /// Every request received, in order.
    public var requests: [PlanRequest] { state.withLock { $0.requests } }

    public func stream(_ request: PlanRequest) -> AsyncThrowingStream<PlanEvent, any Error> {
        let (number, step) = state.withLock { s -> (Int, Step?) in
            s.requests.append(request)
            return (s.requests.count, s.next < steps.count ? steps[s.next] : nil)
        }
        var reply = finish
        if let step {
            if let text = step(ModelTurn(number: number, request: request)) {
                reply = text
                state.withLock { $0.next += 1 }
            } else {
                reply = "wait 300"
            }
        }
        let text = reply.hasSuffix("\n") ? reply : reply + "\n"
        return AsyncThrowingStream { c in
            c.yield(.text(text))
            c.yield(.finished)
            c.finish()
        }
    }
}

/// A model that answers the calibration request from the picture's known
/// layout instead of looking at it: in pixels, on the 0–1000 grid, or
/// always the same point (a model that cannot place anything).
public final class FakeCalibrationPlanner: Planner {
    public enum Style: String, Sendable, CaseIterable {
        case pixels
        case norm1000
        case blind
    }

    public let info: ModelInfo
    public let style: Style

    public init(_ style: Style, info: ModelInfo = BenchModels.fakeInfo) {
        self.style = style
        self.info = info
    }

    /// The reply this model gives.
    public var reply: String {
        CalibrationImage.centers.enumerated().map { i, c in
            // A few pixels off, the way a good model is.
            let dx = [3, -2, 1, -4, 2, 0, -1, 4, -3][i]
            let dy = [-2, 3, 0, 2, -3, 1, 4, -1, 2][i]
            let x = c.x + dx
            let y = c.y + dy
            switch style {
            case .pixels: return "click \(x) \(y)"
            case .norm1000:
                let nx = (Double(x) * 1000 / Double(CalibrationImage.width)).rounded()
                let ny = (Double(y) * 1000 / Double(CalibrationImage.height)).rounded()
                return "click \(Int(nx)) \(Int(ny))"
            case .blind: return "click 640 400"
            }
        }.joined(separator: "\n") + "\n"
    }

    public func stream(_ request: PlanRequest) -> AsyncThrowingStream<PlanEvent, any Error> {
        let text = reply
        return AsyncThrowingStream { c in
            c.yield(.text(text))
            c.yield(.finished)
            c.finish()
        }
    }
}
