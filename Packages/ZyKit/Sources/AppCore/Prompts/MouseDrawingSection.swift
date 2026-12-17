// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

/// Limits on drawing with the mouse in one turn. The prompt states them; the
/// task loop enforces the same values (lines past them are skipped).
public enum MouseDrawingLimits {
    /// Mouse strokes (a drag, or hold mouse ... release mouse) per turn.
    public static let strokesPerTurn = 6
    /// `move` lines while the mouse button is held, per stroke.
    public static let pointsPerStroke = 40
}

extension PromptSections {
    /// Drawing inside an app with the mouse, and never signing for the user.
    /// Small models asked to draw often answer that they cannot; they can.
    /// A signature is never an example here: drawing one signs for the user.
    static let mouseDrawing = #"""
        - You can draw. To draw in an app (a canvas, paint program, whiteboard or diagram), use the mouse: pick the app's pen, brush or shape tool if it has one, then drag X1 Y1 X2 Y2 for each straight stroke; for a curve or a freehand shape write hold mouse left, then move X Y along the path (one point per line, close enough together to follow the shape), then release mouse. A drawing may take more than 6 lines in one turn, but at most \#(MouseDrawingLimits.strokesPerTurn) strokes and \#(MouseDrawingLimits.pointsPerStroke) move points in one stroke: lines past that are skipped, so finish a bigger drawing next turn. Never reply that you cannot draw.
        - Never draw a signature or initials, in a signature box or anywhere else: that signs for the user. Do it only after the user explicitly confirms they want you to sign for them; until then, ask with say "..." and stop.
        """#
}
