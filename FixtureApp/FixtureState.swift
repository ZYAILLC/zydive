import AppKit

/// Everything the fixture shows that can change. Views are rebuilt from it
/// when the language changes, so switching keeps what was typed and done.
@MainActor
final class FixtureState {
    var section: Section = .search

    // Search
    var query = ""
    var searched: String?
    var results: [String] = []
    var opened: String?

    // Form
    var name = ""
    var city = ""
    var submissions = 0

    // Controls
    var password = ""
    var deleteOutcome: String?  // nil, "deleted" or "cancelled"
    var lastIcon: FixtureContent.Icon?
    var delayedVisible = false
    /// When the delayed button appears: 2 seconds after the section opened.
    var delayedDue = Date()
    var delayedPressed = 0

    // List
    var selectedRow: Int?

    // Canvas
    var strokes: [[CGPoint]] = []
    var fileInFolder = false

    // Chat window
    var contact: FixtureContent.Contact?
    var draft = ""
    var messages: [String: [String]] = [:]  // contact id -> sent texts
    var chatNotice: String?  // string key of a notice under the field

    // Movable window
    var pings = 0
}
