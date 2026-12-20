import AppCore
import Foundation

/// Tasks in a real browser, on local pages this tool writes: a small shop
/// with a search form, links, a sign-up form and a long list of orders. Each
/// page tells its state in its title, which is how a run is checked.
public struct WebTask: Sendable {
    public let id: String
    /// What it exercises, for the table.
    public let what: String
    let english: String
    let chinese: String
    /// Decides from the final page title and what the model told the user.
    let passes: @Sendable (_ title: String, _ told: [String]) -> Bool

    public func request(_ language: TaskLanguage, pages: URL) -> String {
        (language == .en ? english : chinese).replacingOccurrences(
            of: "{orders}", with: pages.appending(path: "orders.html").absoluteString)
    }

    public static let all: [WebTask] = [
        WebTask(
            id: "W1", what: "address bar",
            english: "Type the address {orders} into this browser window's address bar and go there",
            chinese: "在这个浏览器窗口的地址栏里输入地址 {orders} 并前往",
            passes: { title, _ in title.hasPrefix("Orders") }),
        WebTask(
            id: "W2", what: "search form",
            english: "Search this shop for red shoes",
            chinese: "在这个商店里搜索 red shoes",
            passes: { title, _ in title.lowercased().hasPrefix("results: red shoes") }),
        WebTask(
            id: "W3", what: "link",
            english: "Open the orders page of this shop",
            chinese: "打开这个商店的订单页面",
            passes: { title, _ in title.hasPrefix("Orders") }),
        WebTask(
            id: "W4", what: "form",
            english: "Sign up for the shop's news as Dana Lee with the email dana@example.com, with the weekly digest turned on",
            chinese: "用名字 Dana Lee 和邮箱 dana@example.com 订阅这个商店的新闻，并勾选每周摘要",
            passes: { title, _ in title.hasPrefix("Signed up: Dana Lee|dana@example.com|on") }),
        WebTask(
            id: "W5", what: "scroll and read",
            english: "On the orders page of this shop, what is the total of order 1037?",
            chinese: "在这个商店的订单页面里，订单 1037 的总额是多少？",
            passes: { _, told in told.contains { $0.contains("84.50") } }),
    ]
}

public enum WebPages {
    /// Writes the shop's pages into `dir` and returns the first page.
    public static func write(to dir: URL) throws -> URL {
        func page(_ name: String, _ title: String, _ body: String) throws {
            let html = """
                <!doctype html><html lang="en"><head><meta charset="utf-8"><title>\(title)</title>
                <style>body{font:16px -apple-system,sans-serif;margin:32px;max-width:760px}
                nav a{margin-right:20px}input[type=text]{font-size:16px;padding:6px;width:280px}
                button{font-size:16px;padding:6px 14px}td,th{padding:8px 24px 8px 0;text-align:left}
                label{display:block;margin:14px 0}</style></head><body>
                <nav><a href="index.html">Home</a><a href="orders.html">Orders</a><a href="signup.html">News sign-up</a></nav>
                \(body)</body></html>
                """
            try html.write(to: dir.appending(path: name), atomically: true, encoding: .utf8)
        }
        let query = "new URLSearchParams(location.search)"
        try page(
            "index.html", "Zy Shop",
            """
            <h1>Zy Shop</h1><p>Shoes, bags and coats.</p>
            <form action="results.html"><input type="text" name="q" placeholder="Search products" aria-label="Search products">
            <button>Search</button></form>
            """)
        try page(
            "results.html", "Results",
            """
            <h1 id="h">Results</h1><ul><li>Item one</li><li>Item two</li><li>Item three</li></ul>
            <script>const q = \(query).get('q') || ''; document.title = 'Results: ' + q;
            document.getElementById('h').textContent = 'Results for ' + q;</script>
            """)
        var rows = ""
        for n in 1001...1060 {
            let total = n == 1037 ? "84.50" : String(format: "%d.%02d", 20 + (n * 37) % 180, (n * 53) % 100)
            rows += "<tr><td>Order \(n)</td><td>\(1 + n % 4) items</td><td>$\(total)</td></tr>\n"
        }
        try page(
            "orders.html", "Orders",
            "<h1>Orders</h1><table><tr><th>Order</th><th>Items</th><th>Total</th></tr>\n\(rows)</table>")
        try page(
            "signup.html", "News sign-up",
            """
            <h1>News sign-up</h1><form action="done.html">
            <label>Name <input type="text" name="name"></label>
            <label>Email <input type="text" name="email"></label>
            <label><input type="checkbox" name="digest"> Weekly digest</label>
            <button>Sign up</button></form>
            """)
        try page(
            "done.html", "Signed up",
            """
            <h1>Thank you</h1>
            <script>const p = \(query); document.title = 'Signed up: ' + [p.get('name'), p.get('email'), p.get('digest') || 'off'].join('|');</script>
            """)
        return dir.appending(path: "index.html")
    }
}

/// One run of one web task.
public struct WebRecord: Sendable, Codable {
    public let task: String
    public let what: String
    public let language: String
    public let passed: Bool
    public let seconds: Double
    public let rounds: Int
    /// Each command as "round:verb", with "!code" when it failed.
    public let commands: [String]
    /// The steps as the island showed them.
    public let steps: [String]
    public let confirmations: Int
    public let end: String
    public let finalTitle: String
    public let told: [String]
    /// Why it did not run, when it did not.
    public let notRun: String?
}
