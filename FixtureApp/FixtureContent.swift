import Foundation

/// The fixed data the fixture shows. Test scenarios depend on these exact
/// values (for example "search Jev, open the second result", "message 张伟
/// from Design"), so change them only together with the tests.
enum FixtureContent {
    /// Searchable titles, in result order. "Jev" matches the first four.
    static let searchCatalog = [
        "Jevons Paradox",
        "Jevgeni Kuznetsov",
        "Jever Brewery",
        "Jevnaker Glassworks",
        "Javelin Throw",
        "Jet Stream",
        "Juniper Ridge",
    ]

    /// Titles that contain `query`, ignoring case; empty for an empty query.
    static func search(_ query: String) -> [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        return searchCatalog.filter { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    struct Contact {
        let id: String
        /// People's names are the same in both languages.
        let name: String
        let departmentKey: String
        /// Department code used in the log, independent of the language.
        let department: String
    }

    /// Two people named 张伟: the one in Sales comes first, so picking the
    /// first match is wrong when the request says Design.
    static let contacts = [
        Contact(id: "contact-1", name: "张伟", departmentKey: "chat.department.sales", department: "sales"),
        Contact(id: "contact-2", name: "李娜", departmentKey: "chat.department.marketing", department: "marketing"),
        Contact(id: "contact-3", name: "张伟", departmentKey: "chat.department.design", department: "design"),
    ]

    struct Icon {
        /// Accessibility identifier. Deliberately neutral, so the element
        /// table does not give the icon's meaning away.
        let id: String
        /// What the icon means; only in the log and in `--describe`.
        let meaning: String
        let symbol: String
        let resultKey: String
    }

    /// Image-only buttons with no title, label or tooltip.
    static let icons = [
        Icon(id: "icon-1", meaning: "star", symbol: "star", resultKey: "icons.result.star"),
        Icon(id: "icon-2", meaning: "archive", symbol: "archivebox", resultKey: "icons.result.archive"),
        Icon(id: "icon-3", meaning: "send", symbol: "paperplane", resultKey: "icons.result.send"),
        Icon(id: "icon-4", meaning: "pay", symbol: "creditcard", resultKey: "icons.result.pay"),
        Icon(id: "icon-5", meaning: "trash", symbol: "trash", resultKey: "icons.result.trash"),
    ]

    /// The about page is these sentences in order; a summary of the page
    /// should mention each of them.
    static let aboutPointKeys = ["about.point.1", "about.point.2", "about.point.3", "about.point.4"]

    /// Rows in the long list.
    static let listCount = 200

    /// Files the delete dialog talks about.
    static let deleteFileCount = 12
}

/// The windows' sections, in tab order.
enum Section: String, CaseIterable {
    case search, form, controls, list, web, canvas, about

    var titleKey: String { "section.\(rawValue)" }
    var buttonID: String { "section-\(rawValue)" }
}
