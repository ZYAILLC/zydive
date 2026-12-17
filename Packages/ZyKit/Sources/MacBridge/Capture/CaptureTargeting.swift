import AppCore
import Foundation

/// Which display to capture. Pure, so the multi-display rules are testable.
public enum CaptureTargeting {
    /// The display under a point (Quartz global points), if any.
    public static func display(under p: (x: Double, y: Double), in displays: [DisplayGeometry]) -> DisplayGeometry? {
        displays.first { $0.contains(p.x, p.y) }
    }

    /// Area of `r` on display `d`, in square points.
    static func overlap(_ r: CaptureSource.Rect, _ d: DisplayGeometry) -> Double {
        let w = min(r.x + r.w, d.x + d.widthPt) - max(r.x, d.x)
        let h = min(r.y + r.h, d.y + d.heightPt) - max(r.y, d.y)
        return w > 0 && h > 0 ? w * h : 0
    }

    /// The display that shows an app's windows. Stays on `current` while any
    /// of the windows is on it (no jumping back and forth when a window
    /// straddles two displays); otherwise the display with the largest window
    /// area. Windows under 8 points are ignored, as by the crop. Nil when no
    /// window is on any display.
    public static func display(for windows: [CaptureSource.Rect], current: UInt32?, in displays: [DisplayGeometry]) -> DisplayGeometry? {
        let real = windows.filter { $0.w >= 8 && $0.h >= 8 }
        if let current, let d = displays.first(where: { $0.id == current }), real.contains(where: { overlap($0, d) > 0 }) {
            return d
        }
        var best: (DisplayGeometry, Double)?
        for d in displays {
            let area = real.reduce(0) { $0 + overlap($1, d) }
            if area > 0, area > (best?.1 ?? 0) { best = (d, area) }
        }
        return best?.0
    }
}
