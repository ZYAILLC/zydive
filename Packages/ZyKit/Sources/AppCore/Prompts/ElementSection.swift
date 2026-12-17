// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

extension PromptSections {
    /// Element commands, added to the execute prompt when the turn lists the
    /// front app's accessibility elements as `#N`.
    static let executeElements = #"""

        Element commands (this turn lists the app's accessibility elements as #N):
        press #N                  (press a button, link, checkbox, tab or menu item; on a text field it focuses it)
        type #N "text"            (focus field #N and type into it)
        focus #N                  (focus element #N)
        - Prefer these over coordinates whenever the element you need is in the list: they are faster and do not miss.
        - Elements marked (in open menu), (in open popover), (in open sheet) or (in open dialog) are on top and listed first. When one matches, use it: a control with the same name behind it may be covered.
        - Use coordinates only for things the list does not have. If an element command fails with stale_target, the app changed: use the next turn's list.

        """#

    /// Element ids in Guide mode: pointing, never acting.
    static let guideElements = #"""

        Element ids (this turn lists the app's accessibility elements as #N):
        point #N "label"          (point at element #N; exact, use it whenever the element is in the list)
        - An element marked (in open menu), (in open popover), (in open sheet) or (in open dialog) is on top: point at it rather than a control with the same name behind it.

        """#

    /// Overlay shapes that follow an element, in both modes.
    static let drawOnElements = #"""
        box #N "label"   circle #N   arrow #N "label"   step K #N "label"   label #N "text"   answer #N "text"
                                  (draw on element #N; it stays on the element when the window moves)

        """#
}
