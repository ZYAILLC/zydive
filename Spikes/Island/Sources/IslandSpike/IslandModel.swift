import AppKit
import Combine

/// Everything the island view shows. The controller owns it; the view only
/// reads it and calls `go`/`focusField`.
@MainActor
final class IslandModel: ObservableObject {
    @Published var state: IslandState = .idle
    @Published var layout: IslandLayout
    @Published var reduceMotion = false
    /// Debug: draw a magenta block inside the island (capture test).
    @Published var marker = false
    @Published var stateStart = Date()
    @Published var fieldText = ""
    /// Bumped to ask the view to focus the text field.
    @Published var focusRequest = 0
    let copy: Copy
    /// Fixed elapsed seconds for offscreen rendering; nil means live.
    var fixedElapsed: Double?

    /// Last island and text-field frames reported by the view, panel-local,
    /// top-left origin.
    var shapeRect: CGRect = .null
    var fieldRect: CGRect = .null

    /// Wired by the controller.
    var onGo: ((IslandState) -> Void)?
    var onFocusField: (() -> Void)?

    init(layout: IslandLayout, copy: Copy) {
        self.layout = layout
        self.copy = copy
    }

    func go(_ s: IslandState) {
        if let onGo { onGo(s) } else { state = s }
    }

    func focusField() {
        onFocusField?()
        focusRequest += 1
    }

    func elapsed(at date: Date) -> Double {
        fixedElapsed ?? max(0, date.timeIntervalSince(stateStart))
    }
}
