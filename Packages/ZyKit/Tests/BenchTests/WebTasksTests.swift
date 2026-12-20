import AppCore
import Foundation
import Testing

@testable import Bench

/// The web tasks' pages and checks; nothing is opened here.
struct WebTasksTests {
    @Test func theWebOptionIsOffUnlessAsked() throws {
        #expect(try BenchOptions.parse(["--web"]).web)
        #expect(try !BenchOptions.parse([]).web)
    }

    @Test func thePagesAreWrittenAndTheOrderIsFarDownTheList() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "web-tasks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try WebPages.write(to: dir)
        #expect(first.lastPathComponent == "index.html")
        for name in ["index.html", "results.html", "orders.html", "signup.html", "done.html"] {
            #expect(FileManager.default.fileExists(atPath: dir.appending(path: name).path))
        }
        let orders = try String(contentsOf: dir.appending(path: "orders.html"), encoding: .utf8)
        let rows = orders.components(separatedBy: "<tr>")
        let at = try #require(rows.firstIndex { $0.contains("Order 1037") })
        #expect(at > 30 && rows[at].contains("$84.50"))
        // The total asked for appears once.
        #expect(orders.components(separatedBy: "84.50").count == 2)
    }

    @Test func eachTaskIsCheckedByThePageTitleOrTheAnswer() throws {
        let pages = URL(filePath: "/tmp/pages")
        let byID = Dictionary(uniqueKeysWithValues: WebTask.all.map { ($0.id, $0) })
        #expect(WebTask.all.map(\.id) == ["W1", "W2", "W3", "W4", "W5"])
        let w1 = try #require(byID["W1"])
        for language in TaskLanguage.allCases {
            #expect(w1.request(language, pages: pages).contains("file:///tmp/pages/orders.html"))
        }
        #expect(w1.passes("Orders", []) && !w1.passes("Zy Shop", []))
        let w2 = try #require(byID["W2"])
        #expect(w2.passes("Results: red shoes", []) && w2.passes("Results: Red Shoes", []) && !w2.passes("Results: ", []))
        let w4 = try #require(byID["W4"])
        #expect(w4.passes("Signed up: Dana Lee|dana@example.com|on", []))
        #expect(!w4.passes("Signed up: Dana Lee|dana@example.com|off", []))
        let w5 = try #require(byID["W5"])
        #expect(w5.passes("Orders", ["The total is $84.50."]) && !w5.passes("Orders", ["It is $48.50."]))
    }
}
