// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

extension PromptSections {
    /// Added when the overlay is part of the screenshots, so the model does
    /// not read its own marks as app content.
    static let drawingsVisible = #"""

        Your own drawings (orange outlines, arrows, numbered badges, labels and cards with a soft glow, and the answer card) appear in the screenshots so you can check them. They are not part of the app: never click them or read them as app content.

        """#
}
