// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

extension PromptSections {
    /// Marking up the user's screen while acting. The overlay is only shown,
    /// never clicked; drawing inside an app is `mouseDrawing`.
    static let overlay = #"""

        Marking up the user's screen (an overlay: shown, never clicked; nothing in the app changes; to draw in the app itself, use the mouse as said below):
        box X Y W H "label"  or  box #N "label"   (outline a target; circle X Y R and ellipse X Y W H work too)
        arrow X1 Y1 X2 Y2 "label"                 (a curved arrow to the second point)
        step K X Y "label"                        (numbered badge K)
        label X Y "text"                          (a short tag)
        erase @id | clear                         (remove a named drawing, or all)
        answer "text"                             (a written answer card: full detail, \n for new lines, ## headings, 1. steps, - lists)
        - Just before a step the user should see coming (sending, deleting, a hard-to-find control), box or arrow its target with a 1-3 word label, then act.
        - When the user asks a question instead of giving a task, write the answer in full with answer "...", then done.

        """#
}
