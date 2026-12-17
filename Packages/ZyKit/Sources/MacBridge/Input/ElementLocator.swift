// Portions derived from Freefall (MIT). See NOTICE.
import AppCore
import ApplicationServices
import CoreGraphics
import Foundation

/// Why a `#N` element could not be acted on.
enum ElementLookupFailure: Error, Equatable {
    /// Something else is there now: another role, another name, or the
    /// element moved since the table was read.
    case stale(String)
    /// Nothing of the target app is there.
    case missing(String)
}

/// Finds the live accessibility element for a row of an element table.
///
/// The element reader can plug in a precise lookup (it holds the elements it
/// listed); the default below finds the element again by its place, role
/// and names, which needs nothing but the table row.
protocol ElementLocating: Sendable {
    func locate(_ info: UIElementInfo, mapping: Mapping, app: any AXInputNode, pid: pid_t) -> Result<any AXInputNode, ElementLookupFailure>
}

/// Finds an element at the centre of its listed rectangle (asking the
/// target app itself, so it works while other windows cover it), then
/// checks role, names and rectangle against the table row.
struct AXElementLocator: ElementLocating {
    /// Screenshot pixels a rectangle may move from rounding alone.
    static let tolerance = 2

    func locate(_ info: UIElementInfo, mapping: Mapping, app: any AXInputNode, pid: pid_t) -> Result<any AXInputNode, ElementLookupFailure> {
        let c = info.rect.center
        let g = mapping.toGlobal(Double(c.x), Double(c.y))
        let point = CGPoint(x: g.x, y: g.y)
        var candidates: [any AXInputNode] = []
        if let hit = app.element(at: point) {
            var n: (any AXInputNode)? = hit
            for _ in 0..<6 {
                guard let cur = n else { break }
                candidates.append(cur)
                n = cur.parent
            }
            candidates.append(contentsOf: Self.descendants(of: hit, containing: point, limit: 400))
        }
        var nearMiss: String?
        for node in candidates {
            switch Self.compare(info, node, mapping: mapping, pid: pid) {
            case nil: return .success(node)
            case let why?:
                if nearMiss == nil, why != "role changed" || Self.samePlace(info, node, mapping: mapping) { nearMiss = why }
            }
        }
        // Not under the point: walk the app's windows (an element whose
        // window moved, or one the hit test does not reach).
        var stack = app.windows
        var seen = 0
        while let n = stack.popLast(), seen < 4000 {
            seen += 1
            switch Self.compare(info, n, mapping: mapping, pid: pid) {
            case nil:
                return .success(n)
            case "frame changed"?:
                // The same element somewhere else: it moved.
                nearMiss = nearMiss ?? "frame changed"
            case let why?:
                // Something else in the listed place: it changed.
                if Self.samePlace(info, n, mapping: mapping) { nearMiss = nearMiss ?? why }
            }
            stack.append(contentsOf: n.children)
        }
        if let nearMiss { return .failure(.stale(nearMiss)) }
        return candidates.isEmpty ? .failure(.missing("nothing of the target app at the element")) : .failure(.stale("element changed"))
    }

    private static func descendants(of root: any AXInputNode, containing p: CGPoint, limit: Int) -> [any AXInputNode] {
        var out: [any AXInputNode] = []
        var stack = root.children
        while let n = stack.popLast(), out.count < limit {
            guard let f = n.frame, f.contains(p) else { continue }
            out.append(n)
            stack.append(contentsOf: n.children)
        }
        return out
    }

    static func sameNames(_ info: UIElementInfo, _ node: any AXInputNode) -> Bool {
        let pairs: [(String?, String)] = [
            (info.title, node.title), (info.label, node.label), (info.identifier, node.identifier),
            (info.placeholder, node.placeholder),
        ]
        return pairs.allSatisfy { listed, now in (listed ?? "").isEmpty || listed == now }
    }

    /// Whether `node` sits where the row's rectangle is.
    static func samePlace(_ info: UIElementInfo, _ node: any AXInputNode, mapping: Mapping) -> Bool {
        guard let frame = node.frame, let rect = pixelRect(frame, mapping: mapping) else { return false }
        let t = tolerance
        return abs(rect.x - info.rect.x) <= t && abs(rect.y - info.rect.y) <= t && abs(rect.maxX - info.rect.maxX) <= t
            && abs(rect.maxY - info.rect.maxY) <= t
    }

    /// nil when `node` is still the listed element; otherwise why not.
    static func compare(_ info: UIElementInfo, _ node: any AXInputNode, mapping: Mapping, pid: pid_t) -> String? {
        if node.pid != pid { return "element in another process" }
        if node.role != info.role { return "role changed" }
        if !sameNames(info, node) { return "label changed" }
        guard node.frame != nil else { return "frame unknown" }
        return samePlace(info, node, mapping: mapping) ? nil : "frame changed"
    }

    /// A global rectangle in screenshot pixels (not clipped), or nil when
    /// the mapping is degenerate.
    static func pixelRect(_ r: CGRect, mapping m: Mapping) -> PixelRect? {
        let d = m.display
        guard d.widthPt > 0, d.heightPt > 0 else { return nil }
        let sx = Double(m.shotW) / d.widthPt, sy = Double(m.shotH) / d.heightPt
        let x0 = Int(((r.minX - d.x) * sx).rounded()), y0 = Int(((r.minY - d.y) * sy).rounded())
        let x1 = Int(((r.maxX - d.x) * sx).rounded()), y1 = Int(((r.maxY - d.y) * sy).rounded())
        return PixelRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}
