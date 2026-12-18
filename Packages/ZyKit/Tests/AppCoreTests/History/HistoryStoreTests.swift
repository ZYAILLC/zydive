import Foundation
import Testing

@testable import AppCore

/// History on disk: kept in the private data folder, newest first, within
/// the retention setting, searchable, and deleted one by one or all at once.
@MainActor @Suite struct HistoryStoreTests {
    let clock = StepDate()
    let day: TimeInterval = 86_400

    func store(_ directory: DataDirectory?, _ retention: HistoryRetention = .days30) -> HistoryStore {
        HistoryStore(directory: directory, retention: retention, now: { [clock] in clock.now })
    }

    @Test func recordsSurviveARestartNewestFirstInAPrivateFile() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let directory = DataDirectory(url: tmp.sub("data"))
        let a = store(directory)
        a.add(HistoryFixtures.record("older", at: clock.now.addingTimeInterval(-60)))
        a.add(HistoryFixtures.record("newer", at: clock.now))
        a.add(HistoryFixtures.record("middle", at: clock.now.addingTimeInterval(-30)))

        let b = store(directory)
        b.load()
        #expect(b.records.map(\.request) == ["newer", "middle", "older"])
        #expect(b.records == a.records)
        #expect(mode(try directory.file(HistoryStore.fileName)) == 0o600)
        #expect(mode(directory.url) == 0o700)
        #expect(try directory.fileNames() == [HistoryStore.fileName])
    }

    @Test func retentionDropsOldRecordsOnLoadAndAsTimePasses() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let directory = DataDirectory(url: tmp.sub("data"))
        let forever = store(directory, .forever)
        for age in [1.0, 6, 8, 29, 31, 400] {
            forever.add(HistoryFixtures.record("\(Int(age)) days", at: clock.now.addingTimeInterval(-age * day)))
        }
        #expect(forever.records.count == 6)

        let month = store(directory, .days30)
        month.load()
        #expect(month.records.map(\.request) == ["1 days", "6 days", "8 days", "29 days"])

        // Time passes while the app runs: the window prunes when it opens.
        clock.advance(2 * day)
        month.prune()
        #expect(month.records.map(\.request) == ["1 days", "6 days", "8 days"])

        month.setRetention(.days7)
        #expect(month.records.map(\.request) == ["1 days"])
        let reread = store(directory, .forever)
        reread.load()
        #expect(reread.records.map(\.request) == ["1 days"])
    }

    @Test func turningHistoryOffDropsEverythingAndRecordsNothing() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let directory = DataDirectory(url: tmp.sub("data"))
        let s = store(directory)
        s.add(HistoryFixtures.record("kept", at: clock.now))
        s.setRetention(.off)
        #expect(s.records.isEmpty)
        #expect(!s.isRecording)
        #expect(try directory.read(HistoryStore.fileName) == nil)
        s.add(HistoryFixtures.record("not kept", at: clock.now))
        #expect(s.records.isEmpty)
        #expect(try directory.read(HistoryStore.fileName) == nil)
    }

    @Test func onlyTheNewestRecordsAreKept() {
        let s = store(nil, .forever)
        for i in 0..<(HistoryStore.maxRecords + 3) {
            s.add(HistoryFixtures.record("task \(i)", at: clock.now.addingTimeInterval(Double(i))))
        }
        #expect(s.records.count == HistoryStore.maxRecords)
        #expect(s.records.first?.request == "task \(HistoryStore.maxRecords + 2)")
        #expect(!s.records.contains { $0.request == "task 2" })
        #expect(s.records.contains { $0.request == "task 3" })
    }

    @Test func deleteOneAndDeleteAll() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let directory = DataDirectory(url: tmp.sub("data"))
        let s = store(directory)
        let a = HistoryFixtures.record("a", at: clock.now)
        let b = HistoryFixtures.record("b", at: clock.now.addingTimeInterval(-1))
        s.add(a)
        s.add(b)
        s.delete(a.id)
        #expect(s.records.map(\.id) == [b.id])
        let reread = store(directory)
        reread.load()
        #expect(reread.records.map(\.id) == [b.id])

        s.add(a)
        s.deleteAll()
        #expect(s.records.isEmpty)
        // Delete all leaves no file behind.
        #expect(try directory.fileNames().isEmpty)
        reread.load()
        #expect(reread.records.isEmpty)
    }

    @Test func anUnreadableFileIsReportedAndReplacedAtTheNextSave() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let directory = DataDirectory(url: tmp.sub("data"))
        try directory.write(Data("not json".utf8), to: HistoryStore.fileName)
        let s = store(directory)
        s.load()
        #expect(s.loadFailed)
        #expect(s.records.isEmpty)
        s.add(HistoryFixtures.record("fresh", at: clock.now))
        #expect(!s.loadFailed)
        let reread = store(directory)
        reread.load()
        #expect(reread.records.map(\.request) == ["fresh"])
    }

    @Test func searchMatchesTheRequestAndAppNames() {
        let s = store(nil)
        s.add(HistoryFixtures.record("Reply to Lin Yue", at: clock.now, apps: ["Mail", "Calendar"]))
        s.add(HistoryFixtures.record("Sort desktop screenshots", at: clock.now.addingTimeInterval(-1), apps: ["Finder"]))
        s.add(HistoryFixtures.record("Résumé to PDF", at: clock.now.addingTimeInterval(-2), apps: ["Pages"]))
        s.add(HistoryFixtures.record("把报价单导出成 PDF", at: clock.now.addingTimeInterval(-3), apps: ["表格"]))

        #expect(s.search("").count == 4)
        #expect(s.search("  ").count == 4)
        #expect(s.search("calendar").map(\.request) == ["Reply to Lin Yue"])
        #expect(s.search("FINDER").map(\.request) == ["Sort desktop screenshots"])
        #expect(s.search("resume").map(\.request) == ["Résumé to PDF"])
        #expect(s.search("ｐｄｆ").count == 2)
        #expect(s.search("报价单").map(\.request) == ["把报价单导出成 PDF"])
        #expect(s.search("表格").map(\.request) == ["把报价单导出成 PDF"])
        // Every word must match somewhere.
        #expect(s.search("reply mail").map(\.request) == ["Reply to Lin Yue"])
        #expect(s.search("reply finder").isEmpty)
    }

    @Test func theListIsGroupedByDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Asia/Shanghai"))
        let noon = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 12)))
        let records = [
            HistoryFixtures.record("today late", at: noon),
            HistoryFixtures.record("today early", at: noon.addingTimeInterval(-11 * 3600)),
            HistoryFixtures.record("yesterday", at: noon.addingTimeInterval(-13 * 3600)),
            HistoryFixtures.record("two days ago", at: noon.addingTimeInterval(-2 * day)),
            HistoryFixtures.record("also two days ago", at: noon.addingTimeInterval(-2 * day - 3600)),
        ]
        let groups = HistoryDayGroup.group(records, now: noon, calendar: calendar)
        #expect(groups.map(\.records.count) == [2, 1, 2])
        #expect(groups[0].day == .today)
        #expect(groups[1].day == .yesterday)
        let earlier = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 16)))
        #expect(groups[2].day == .earlier(earlier))
    }
}
