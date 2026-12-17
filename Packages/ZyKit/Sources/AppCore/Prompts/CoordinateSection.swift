// Portions derived from Freefall (MIT). See NOTICE.
import Foundation

extension PromptSections {
    /// What X and Y mean, in the heading of every command list.
    static func coordinates(_ space: CoordinateSpace) -> String {
        switch space {
        case .pixels: "coordinates are pixels in the attached screenshot, origin top-left"
        case .norm1000:
            "coordinates are on a 0-1000 grid over the attached screenshot: 0 0 is top-left, 1000 1000 bottom-right"
        }
    }
}
