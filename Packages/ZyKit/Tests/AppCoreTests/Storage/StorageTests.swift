import Foundation
import Testing

@testable import AppCore

/// A fresh folder under the temporary directory, removed by `cleanUp`.
struct TempFolder {
    let url: URL

    init() {
        url = FileManager.default.temporaryDirectory.appending(
            path: "zk-storage-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: url) }

    func sub(_ name: String) -> URL { url.appending(path: name) }
}

func mode(_ url: URL) -> mode_t? {
    var st = stat()
    guard lstat(url.path(percentEncoded: false), &st) == 0 else { return nil }
    return st.st_mode & 0o7777
}

/// The data folder is 0700, files 0600, writes are atomic, and links or
/// odd names never send data elsewhere.
@Suite struct StorageTests {
    @Test func theFolderIsCreatedPrivateAndAnExistingOneIsTightened() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let data = DataDirectory(url: tmp.sub("a/b/data"))
        try data.prepare()
        #expect(mode(data.url) == 0o700)

        let open = tmp.sub("open")
        try FileManager.default.createDirectory(at: open, withIntermediateDirectories: false)
        chmod(open.path(percentEncoded: false), 0o755)
        try DataDirectory(url: open).prepare()
        #expect(mode(open) == 0o700)
    }

    @Test func filesAreWrittenAs0600WithNoTemporaryFilesLeft() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let data = DataDirectory(url: tmp.sub("data"))
        try data.write(Data("one".utf8), to: "memory.json")
        try data.write(Data("two".utf8), to: "memory.json")
        #expect(try data.read("memory.json") == Data("two".utf8))
        #expect(mode(try data.file("memory.json")) == 0o600)
        #expect(mode(data.url) == 0o700)
        let all = try FileManager.default.contentsOfDirectory(atPath: data.url.path(percentEncoded: false))
        #expect(all == ["memory.json"])
        #expect(try data.fileNames() == ["memory.json"])
    }

    @Test func aLooseFileIsTightenedWhenWrittenOrRead() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let data = DataDirectory(url: tmp.sub("data"))
        try data.prepare()
        let file = try data.file("notes.json")
        FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: Data("x".utf8))
        chmod(file.path(percentEncoded: false), 0o644)
        _ = try data.read("notes.json")
        #expect(mode(file) == 0o600)

        chmod(file.path(percentEncoded: false), 0o666)
        try data.write(Data("y".utf8), to: "notes.json")
        #expect(mode(file) == 0o600)
    }

    @Test func aFailedWriteKeepsTheOldContentAndLeavesNothingBehind() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let data = DataDirectory(url: tmp.sub("data"))
        try data.write(Data("kept".utf8), to: "a.json")
        // A folder where the file should go makes the final rename fail.
        try FileManager.default.createDirectory(at: try data.file("b.json"), withIntermediateDirectories: false)
        #expect(throws: StorageError.self) { try data.write(Data("new".utf8), to: "b.json") }
        #expect(try data.read("a.json") == Data("kept".utf8))
        let all = try FileManager.default.contentsOfDirectory(atPath: data.url.path(percentEncoded: false)).sorted()
        #expect(all == ["a.json", "b.json"])
    }

    @Test func linksAreNeverFollowed() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let elsewhere = tmp.sub("elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: false)
        let secret = elsewhere.appending(path: "target.json")
        FileManager.default.createFile(atPath: secret.path(percentEncoded: false), contents: Data("theirs".utf8))

        // The data folder itself is a link: refused.
        let linkedFolder = tmp.sub("linked")
        try FileManager.default.createSymbolicLink(at: linkedFolder, withDestinationURL: elsewhere)
        #expect(throws: StorageError.notADirectory) { try DataDirectory(url: linkedFolder).prepare() }

        // A file in the folder is a link: reading refuses, writing replaces
        // the link and leaves its target alone.
        let data = DataDirectory(url: tmp.sub("data"))
        try data.prepare()
        try FileManager.default.createSymbolicLink(at: try data.file("memory.json"), withDestinationURL: secret)
        #expect(throws: StorageError.notARegularFile) { try data.read("memory.json") }
        try data.write(Data("ours".utf8), to: "memory.json")
        #expect(try data.read("memory.json") == Data("ours".utf8))
        #expect(FileManager.default.contents(atPath: secret.path(percentEncoded: false)) == Data("theirs".utf8))
    }

    @Test func onlyPlainNamesAreAccepted() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let data = DataDirectory(url: tmp.sub("data"))
        for bad in ["", "../escape.json", "a/b.json", ".hidden", "x\u{0}y", "a:b", "line\nbreak"] {
            #expect(throws: StorageError.invalidName, "\(bad.debugDescription)") { try data.write(Data(), to: bad) }
        }
        #expect(!FileManager.default.fileExists(atPath: tmp.sub("escape.json").path(percentEncoded: false)))
        try data.write(Data("ok".utf8), to: "app-notes.json")
    }

    @Test func jsonRoundTripsAndABrokenFileThrows() throws {
        struct Notes: Codable, Equatable {
            var app: String
            var lines: [String]
            var saved: Date
        }
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let data = DataDirectory(url: tmp.sub("data"))
        let notes = Notes(app: "com.apple.mail", lines: ["Sign as Ann"], saved: Date(timeIntervalSince1970: 1_800_000_000))
        try data.writeJSON(notes, to: "notes.json")
        #expect(try data.readJSON(Notes.self, from: "notes.json") == notes)
        #expect(try data.readJSON(Notes.self, from: "missing.json") == nil)
        try data.write(Data("{broken".utf8), to: "notes.json")
        #expect(throws: DecodingError.self) { try data.readJSON(Notes.self, from: "notes.json") }
    }

    @Test func removeDeletesOneFileAndIgnoresAMissingOne() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let data = DataDirectory(url: tmp.sub("data"))
        try data.write(Data("1".utf8), to: "a.json")
        try data.remove("a.json")
        try data.remove("a.json")
        #expect(try data.read("a.json") == nil)
    }

    @Test func eraseAllRemovesDataLogsAndSettings() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let data = DataDirectory(url: tmp.sub("support/app"))
        try data.write(Data("x".utf8), to: "memory.json")
        let logs = tmp.sub("logs/app")
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: logs.appending(path: "log-1.jsonl").path(percentEncoded: false), contents: Data())
        let backend = MemorySettingsBackend()
        let settings = SettingsStore(backend: backend)
        settings.update { $0.memoryEnabled = false }

        try LocalDataEraser.eraseAll(data: data, logs: logs, settings: settings)
        #expect(!FileManager.default.fileExists(atPath: data.url.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: logs.path(percentEncoded: false)))
        #expect(backend.keys.isEmpty)
        #expect(settings.current.memoryEnabled)

        // Again, with nothing there: no error.
        try LocalDataEraser.eraseAll(data: data, logs: logs, settings: nil)
    }

    @Test func eraseAllRemovesALinkWithoutTouchingWhatItPointsTo() throws {
        let tmp = TempFolder()
        defer { tmp.cleanUp() }
        let other = tmp.sub("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        let keep = other.appending(path: "keep.txt")
        FileManager.default.createFile(atPath: keep.path(percentEncoded: false), contents: Data("k".utf8))
        let logs = tmp.sub("logs")
        try FileManager.default.createSymbolicLink(at: logs, withDestinationURL: other)
        try LocalDataEraser.eraseAll(data: DataDirectory(url: tmp.sub("none")), logs: logs, settings: nil)
        #expect(mode(logs) == nil)
        #expect(FileManager.default.fileExists(atPath: keep.path(percentEncoded: false)))
    }

    @Test func theStandardFolderIsUnderApplicationSupport() {
        let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
        #expect(
            DataDirectory.standard(home: home).url.path(percentEncoded: false)
                == "/Users/someone/Library/Application Support/\(Brand.dataDirectoryName)/")
    }
}
