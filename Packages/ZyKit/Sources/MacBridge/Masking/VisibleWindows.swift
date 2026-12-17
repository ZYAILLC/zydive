import CoreGraphics
import Foundation

/// Which parts of each on-screen window a frame can show, from the window
/// server's front-to-back order (`WindowStack.onScreen()`): metadata only,
/// no titles, no pixels.
public enum VisibleWindows {
    /// The most pieces a visible region is split into. Past it the whole
    /// window counts as visible: more is blacked out, never less.
    static let maxPieces = 64

    /// Big enough to show anything, not fully transparent, finite.
    static func shows(_ w: WindowInfo) -> Bool {
        let r = w.bounds
        return w.alpha > 0 && r.width > 1 && r.height > 1
            && [r.origin.x, r.origin.y, r.size.width, r.size.height].allSatisfy(\.isFinite)
    }

    /// Hides what is behind it: showing and fully opaque.
    static func opaque(_ w: WindowInfo) -> Bool { shows(w) && w.alpha >= 0.999 }

    /// The parts of `rect` that none of `covers` hides, as disjoint rectangles.
    /// Nil when that takes more than `maxPieces` rectangles.
    public static func subtract(_ covers: [CGRect], from rect: CGRect) -> [CGRect]? {
        var pieces = rect.isEmpty ? [] : [rect]
        for c in covers where !c.isEmpty {
            var next: [CGRect] = []
            for p in pieces {
                let cut = p.intersection(c)
                if cut.isNull || cut.isEmpty {
                    next.append(p)
                    continue
                }
                // Above and below the cut over the full width, then left and right of it.
                let parts = [
                    CGRect(x: p.minX, y: p.minY, width: p.width, height: cut.minY - p.minY),
                    CGRect(x: p.minX, y: cut.maxY, width: p.width, height: p.maxY - cut.maxY),
                    CGRect(x: p.minX, y: cut.minY, width: cut.minX - p.minX, height: cut.height),
                    CGRect(x: cut.maxX, y: cut.minY, width: p.maxX - cut.maxX, height: cut.height),
                ]
                next += parts.filter { $0.width > 0 && $0.height > 0 }
            }
            guard next.count <= maxPieces else { return nil }
            pieces = next
        }
        return pieces
    }

    /// For each window in `stack` (front to back), the parts of it a frame
    /// can show: not hidden by an opaque window in front of it that the frame
    /// itself shows (`shownInFrame`). Windows that show nothing get no parts.
    /// A region too fragmented to compute is the whole window.
    public static func parts(_ stack: [WindowInfo], shownInFrame: (WindowInfo) -> Bool) -> [[CGRect]] {
        var covers: [CGRect] = []
        var out: [[CGRect]] = []
        out.reserveCapacity(stack.count)
        for w in stack {
            out.append(shows(w) ? subtract(covers, from: w.bounds) ?? [w.bounds] : [])
            if opaque(w) && shownInFrame(w) { covers.append(w.bounds) }
        }
        return out
    }

    /// Total area of disjoint rectangles, square points.
    public static func area(_ rects: [CGRect]) -> Double {
        rects.reduce(0) { $0 + Double($1.width * $1.height) }
    }
}
