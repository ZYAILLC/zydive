import Foundation
import Testing

@testable import AppCore

@Suite struct UpdateVersionTests {
    @Test func versionsCompareByNumberNotByText() {
        #expect(UpdateVersion("1.10.0")! > UpdateVersion("1.9.9")!)
        #expect(UpdateVersion("2.0.0")! > UpdateVersion("1.99.99")!)
        #expect(UpdateVersion("1.0.1")! > UpdateVersion("1.0.0")!)
        #expect(!(UpdateVersion("1.0.0")! > UpdateVersion("1.0.0")!))
        #expect(UpdateVersion("0.10.3")?.description == "0.10.3")
    }

    @Test func onlyPlainThreePartVersionsRead() {
        for bad in ["1.0", "1.0.0.0", "v1.0.0", "1.0.0-beta", "01.0.0", "1..0", " 1.0.0", "1.0.0 ", "-1.0.0", "1.0.x",
            "1234567.0.0", "１.０.０", ""]
        {
            #expect(UpdateVersion(bad) == nil, "\(bad)")
        }
    }

    @Test func systemVersionsFillMissingParts() {
        #expect(SystemVersion("26") == SystemVersion(major: 26))
        #expect(SystemVersion("26.1")! > SystemVersion("26.0.9")!)
        #expect(SystemVersion("27.0.1")! > SystemVersion("27")!)
        #expect(SystemVersion("26.") == nil)
        #expect(SystemVersion("26.0.0.1") == nil)
    }
}

@Suite struct UpdateManifestTests {
    let key = FakeSigner.key(1)

    func verified(_ data: Data, keys: [Data]? = nil) -> Result<UpdateManifest, UpdateFailure> {
        Result { () throws(UpdateFailure) -> UpdateManifest in
            try UpdateEnvelope.parse(data).verifiedManifest(keys: keys ?? [key], verifier: FakeSigner())
        }
    }

    @Test func aManifestSignedWithATrustedKeyIsRead() throws {
        let data = UpdateSamples.envelope(UpdateSamples.manifestBytes(UpdateSamples.fields()), key: key)
        let manifest = try verified(data).get()
        #expect(manifest.app == UpdateSamples.bundleID)
        #expect(manifest.version == UpdateVersion("1.1.0"))
        #expect(manifest.minimumSystem == SystemVersion(major: 26))
        #expect(manifest.size == 1234)
        #expect(manifest.teamID == UpdateSamples.team)
        #expect(manifest.url.absoluteString == UpdateSamples.archiveURL)
    }

    @Test func aSecondTrustedKeyAlsoVerifies() throws {
        let data = UpdateSamples.envelope(UpdateSamples.manifestBytes(UpdateSamples.fields()), key: FakeSigner.key(2))
        #expect((try? verified(data, keys: [key, FakeSigner.key(2)]).get()) != nil)
    }

    @Test func aForgedManifestIsRefused() {
        let good = UpdateSamples.manifestBytes(UpdateSamples.fields())
        // Signed with a key this build does not trust.
        #expect(verified(UpdateSamples.envelope(good, key: FakeSigner.key(9))) == .failure(.badSignature))
        // A trusted signature over different bytes: the version was raised afterwards.
        let signature = FakeSigner.sign(UpdateEnvelope.signingContext + good, key: key)
        let raised = UpdateSamples.manifestBytes(UpdateSamples.fields(version: "9.9.9"))
        #expect(verified(UpdateSamples.envelope(raised, signature: signature)) == .failure(.badSignature))
        // The signature without the signing context does not count.
        let bare = FakeSigner.sign(good, key: key)
        #expect(verified(UpdateSamples.envelope(good, signature: bare)) == .failure(.badSignature))
        // No signature at all, or a short one.
        #expect(verified(UpdateSamples.envelope(good, signature: Data(count: 64))) == .failure(.badSignature))
        #expect(verified(UpdateSamples.envelope(good, signature: Data(count: 12))) == .failure(.badManifest))
    }

    @Test func withoutKeysNothingIsTrusted() {
        let data = UpdateSamples.envelope(UpdateSamples.manifestBytes(UpdateSamples.fields()), key: key)
        #expect(verified(data, keys: []) == .failure(.noKey))
        #expect(UpdateKeys.decode(["", "not base64", Data(count: 31).base64EncodedString()]).isEmpty)
        #expect(UpdateKeys.decode([Data(count: 32).base64EncodedString()]).count == 1)
    }

    @Test func signedButMalformedManifestsAreRefused() {
        var cases: [[String: Any]] = []
        var extra = UpdateSamples.fields()
        extra["note"] = "x"
        cases.append(extra)
        var missing = UpdateSamples.fields()
        missing.removeValue(forKey: "team_id")
        cases.append(missing)
        cases.append(UpdateSamples.fields(version: "1.1"))
        cases.append(UpdateSamples.fields(app: "bad id/../x"))
        cases.append(UpdateSamples.fields(minimumSystem: "twenty-six"))
        cases.append(UpdateSamples.fields(url: "https://github.com/example/sample/Sample.dmg"))
        cases.append(UpdateSamples.fields(url: "not a url"))
        cases.append(UpdateSamples.fields(size: 0))
        cases.append(UpdateSamples.fields(size: 3 * 1024 * 1024 * 1024))
        cases.append(UpdateSamples.fields(sha256: String(repeating: "AB", count: 32)))
        cases.append(UpdateSamples.fields(sha256: "abc"))
        cases.append(UpdateSamples.fields(team: "team"))
        var schema = UpdateSamples.fields()
        schema["schema"] = 2
        cases.append(schema)
        var boolSize = UpdateSamples.fields()
        boolSize["size"] = true
        cases.append(boolSize)
        var plainNotes = UpdateSamples.fields()
        plainNotes["notes_url"] = "http://example.com/notes"
        cases.append(plainNotes)
        for fields in cases {
            let data = UpdateSamples.envelope(UpdateSamples.manifestBytes(fields), key: key)
            #expect(verified(data) == .failure(.badManifest), "\(fields)")
        }
    }

    @Test func anEnvelopeIsReadStrictly() {
        let manifest = UpdateSamples.manifestBytes(UpdateSamples.fields())
        let good = UpdateSamples.envelope(manifest, key: key)
        #expect((try? UpdateEnvelope.parse(good)) != nil)
        var doc = (try? JSONSerialization.jsonObject(with: good) as? [String: Any]) ?? [:]
        doc["key"] = "extra"
        #expect(throws: UpdateFailure.badManifest) {
            try UpdateEnvelope.parse(try JSONSerialization.data(withJSONObject: doc))
        }
        #expect(throws: UpdateFailure.badManifest) { try UpdateEnvelope.parse(Data("not json".utf8)) }
        #expect(throws: UpdateFailure.tooLarge) {
            try UpdateEnvelope.parse(Data(repeating: 32, count: UpdateEnvelope.maxSize + 1))
        }
    }
}

@Suite struct UpdateFeedTests {
    @Test func theRealFeedAllowsGitHubOverHTTPSOnly() {
        let feed = UpdateFeed.github
        #expect(feed.permits(feed.manifestURL))
        #expect(feed.manifestURL.scheme == "https")
        for ok in [
            "https://github.com/a/b/releases/download/v1.0.0/A.zip",
            "https://objects.githubusercontent.com/x?sig=1",
            "https://release-assets.githubusercontent.com/x",
            "https://GitHub.com:443/a",
        ] {
            #expect(feed.permits(URL(string: ok)!), "\(ok)")
        }
        for bad in [
            "http://github.com/a", "https://github.com.evil.example/a", "https://evil.example/github.com",
            "https://user:pass@github.com/a", "https://github.com:8443/a", "ftp://github.com/a",
            "http://127.0.0.1:8080/latest.json", "file:///tmp/a.zip",
        ] {
            #expect(!feed.permits(URL(string: bad)!), "\(bad)")
        }
    }

    @Test func aLoopbackTestFeedAllowsItsOwnPortOnly() throws {
        let feed = try #require(UpdateFeed.loopback(URL(string: "http://127.0.0.1:8123/latest.json")!))
        #expect(feed.permits(URL(string: "http://127.0.0.1:8123/a.zip")!))
        #expect(!feed.permits(URL(string: "http://127.0.0.1:8124/a.zip")!))
        #expect(!feed.permits(URL(string: "http://192.168.1.2:8123/a.zip")!))
        #expect(!feed.permits(URL(string: "https://github.com/a")!))
        #expect(UpdateFeed.loopback(URL(string: "http://example.com:8123/latest.json")!) == nil)
        #expect(UpdateFeed.loopback(URL(string: "http://127.0.0.1/latest.json")!) == nil)
        #expect(UpdateFeed.loopback(URL(string: "https://127.0.0.1:8123/latest.json")!) == nil)
    }
}
