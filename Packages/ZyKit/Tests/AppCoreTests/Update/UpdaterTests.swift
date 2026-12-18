import Foundation
import Synchronization
import Testing

@testable import AppCore

/// The update flow with a scripted network and disk: every refusal leaves
/// the running app as it was, and nothing is fetched that is not needed.
@Suite struct UpdaterTests {
    @Test func withoutATrustedKeyNothingIsAsked() async throws {
        var rig = try UpdateRig()
        defer { rig.cleanUp() }
        rig.keys = []
        rig.publish()
        #expect(await rig.updater().check() == .failed(.noKey))
        #expect(rig.transport.requests.isEmpty)
    }

    @Test func aNewerSignedReleaseIsOfferedWithOneRequest() async throws {
        let rig = try UpdateRig()
        defer { rig.cleanUp() }
        rig.publish()
        let result = await rig.updater().check()
        guard case .available(let offer) = result else {
            Issue.record("expected an offer, got \(result)")
            return
        }
        #expect(offer.manifest.version == UpdateVersion("1.1.0"))
        #expect(offer.current == UpdateVersion("1.0.0"))
        #expect(rig.transport.requests == [UpdateFeed.github.manifestURL])
    }

    @Test func checkFailuresAreReportedByCode() async throws {
        let rig = try UpdateRig()
        defer { rig.cleanUp() }
        rig.transport.answer(rig.feed.manifestURL, .failure(.rateLimited))
        #expect(await rig.updater().check() == .failed(.rateLimited))
        rig.transport.answer(rig.feed.manifestURL, .data(Data("<html>".utf8)))
        #expect(await rig.updater().check() == .failed(.badManifest))
    }

    @Test func aForgedManifestIsRefusedBeforeAnythingIsDownloaded() async throws {
        let rig = try UpdateRig()
        defer { rig.cleanUp() }
        rig.publish(key: FakeSigner.key(66))
        #expect(await rig.updater().check() == .failed(.badSignature))
        #expect(rig.transport.requests == [rig.feed.manifestURL])
        #expect(rig.installedVersion == "1.0.0")
    }

    @Test func aDowngradeIsNeverOfferedNorInstalled() async throws {
        let rig = try UpdateRig(runningVersion: "1.2.0")
        defer { rig.cleanUp() }
        rig.publish(UpdateSamples.fields(version: "1.1.0"))
        let updater = rig.updater()
        #expect(await updater.check() == .upToDate)
        // Even when handed an offer for it directly.
        let offer = UpdateOffer(manifest: UpdateSamples.manifest(), current: UpdateVersion("1.2.0")!)
        #expect(await updater.prepare(offer) == .failure(.downgrade))
        #expect(rig.transport.requests.count == 1)
        let staged = StagedUpdate(offer: offer, app: await updater.stagedURL)
        #expect(await updater.install(staged) == .downgrade)
        #expect(rig.installedVersion == "1.2.0")
        #expect(rig.installer.snapshot.replaced == 0)
    }

    @Test func aWrongHashIsRefusedAndTheDownloadDeleted() async throws {
        let rig = try UpdateRig()
        defer { rig.cleanUp() }
        rig.publish()
        rig.transport.reportSHA(String(repeating: "cd", count: 32))
        let updater = rig.updater()
        guard case .available(let offer) = await updater.check() else { Issue.record("no offer"); return }
        #expect(await updater.prepare(offer) == .failure(.hashMismatch))
        #expect(rig.installer.snapshot.extracted == 0)
        #expect(!FileManager.default.fileExists(atPath: rig.work.path(percentEncoded: false)))
        #expect(rig.installedVersion == "1.0.0")
    }

    @Test func aShortDownloadIsRefused() async throws {
        let rig = try UpdateRig()
        defer { rig.cleanUp() }
        rig.publish(UpdateSamples.fields(size: 1234), archive: Data(repeating: 1, count: 1000))
        let updater = rig.updater()
        guard case .available(let offer) = await updater.check() else { Issue.record("no offer"); return }
        #expect(await updater.prepare(offer) == .failure(.sizeMismatch))
        #expect(rig.installer.snapshot.extracted == 0)
    }

    @Test func aWrongTeamIsRefusedAndNothingIsReplaced() async throws {
        let rig = try UpdateRig()
        defer { rig.cleanUp() }
        rig.publish()
        rig.installer.set {
            $0.candidate = CodeSignatureFacts(
                valid: true, identifier: UpdateSamples.bundleID, teamID: UpdateSamples.otherTeam, adhoc: false,
                appleAnchoredTeam: true, developerID: true)
        }
        let updater = rig.updater()
        guard case .available(let offer) = await updater.check() else { Issue.record("no offer"); return }
        #expect(await updater.prepare(offer) == .failure(.wrongTeam))
        #expect(!FileManager.default.fileExists(atPath: (await updater.stagedURL).path(percentEncoded: false)))
        #expect(rig.installedVersion == "1.0.0")
    }

    @Test func aManifestNamingAnotherTeamStopsBeforeTheDownload() async throws {
        let rig = try UpdateRig()
        defer { rig.cleanUp() }
        rig.publish(UpdateSamples.fields(team: UpdateSamples.otherTeam))
        let updater = rig.updater()
        guard case .available(let offer) = await updater.check() else { Issue.record("no offer"); return }
        #expect(await updater.prepare(offer) == .failure(.wrongTeam))
        #expect(rig.transport.requests.count == 1)
    }

    @Test func anUnsignedRunningBuildDoesNotDownload() async throws {
        let rig = try UpdateRig()
        defer { rig.cleanUp() }
        rig.publish()
        rig.installer.set {
            $0.running = CodeSignatureFacts(
                valid: true, identifier: UpdateSamples.bundleID, teamID: nil, adhoc: true, appleAnchoredTeam: false,
                developerID: false)
        }
        let updater = rig.updater()
        guard case .available(let offer) = await updater.check() else { Issue.record("no offer"); return }
        #expect(await updater.prepare(offer) == .failure(.runningUnsigned))
        #expect(rig.transport.requests.count == 1)
    }

    @Test func theUnpackedAppMustBeThePromisedVersion() async throws {
        let rig = try UpdateRig()
        defer { rig.cleanUp() }
        rig.publish()
        rig.installer.set { $0.archiveApp = BundleFacts(bundleID: UpdateSamples.bundleID, version: UpdateVersion("1.0.5")!) }
        let updater = rig.updater()
        guard case .available(let offer) = await updater.check() else { Issue.record("no offer"); return }
        #expect(await updater.prepare(offer) == .failure(.bundleMismatch))
        rig.installer.set { $0.archiveApp = nil }
        #expect(await updater.prepare(offer) == .failure(.badArchive))
    }

    @Test func aReadOnlyOrTranslocatedAppIsToldBeforeDownloading() async throws {
        var rig = try UpdateRig()
        defer { rig.cleanUp() }
        rig.publish()
        rig.installer.set { $0.writable = false }
        guard case .available(let offer) = await rig.updater().check() else { Issue.record("no offer"); return }
        #expect(await rig.updater().prepare(offer) == .failure(.notWritable))
        rig.installer.set { $0.writable = true }
        rig.running.url = URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/1/d/Sample.app")
        #expect(await rig.updater().prepare(offer) == .failure(.translocated))
        #expect(rig.transport.requests.count == 1)
    }

    @Test func anUpgradeIsStagedNextToTheAppThenInstalled() async throws {
        let rig = try UpdateRig()
        defer { rig.cleanUp() }
        rig.publish()
        let updater = rig.updater()
        guard case .available(let offer) = await updater.check() else { Issue.record("no offer"); return }
        let fractions = Mutex<[Double]>([])
        let staged = try await updater.prepare(offer) { f in fractions.withLock { $0.append(f) } }.get()
        #expect(staged.app.path(percentEncoded: false).hasSuffix("/Apps/.Sample-update.app/"))
        #expect(BundleFacts.read(staged.app)?.version == UpdateVersion("1.1.0"))
        #expect(fractions.withLock { $0 }.last == 1)
        // The work folder is emptied; the running app is untouched until install.
        #expect(!FileManager.default.fileExists(atPath: rig.work.path(percentEncoded: false)))
        #expect(rig.installedVersion == "1.0.0")
        #expect(await updater.install(staged) == nil)
        #expect(rig.installedVersion == "1.1.0")
        #expect(!FileManager.default.fileExists(atPath: staged.app.path(percentEncoded: false)))
        #expect(rig.installer.snapshot.replaced == 1)
    }

    @Test func theStagedCopyIsCheckedAgainBeforeTheSwap() async throws {
        let rig = try UpdateRig()
        defer { rig.cleanUp() }
        rig.publish()
        let updater = rig.updater()
        guard case .available(let offer) = await updater.check() else { Issue.record("no offer"); return }
        let staged = try await updater.prepare(offer).get()
        // Something changed the staged copy while it waited.
        rig.installer.set { $0.staged = CodeSignatureFacts.unsigned }
        #expect(await updater.install(staged) == .signatureBroken)
        #expect(rig.installedVersion == "1.0.0")
        #expect(!FileManager.default.fileExists(atPath: staged.app.path(percentEncoded: false)))
        // Only the updater's own staging place is ever installed from.
        let elsewhere = StagedUpdate(offer: offer, app: rig.root.appending(path: "Other.app"))
        #expect(await updater.install(elsewhere) == .installFailed)
    }

    @Test func aFailedSwapLeavesTheAppAsItWas() async throws {
        let rig = try UpdateRig()
        defer { rig.cleanUp() }
        rig.publish()
        let updater = rig.updater()
        guard case .available(let offer) = await updater.check() else { Issue.record("no offer"); return }
        let staged = try await updater.prepare(offer).get()
        rig.installer.set { $0.replaceFails = true }
        #expect(await updater.install(staged) == .installFailed)
        #expect(rig.installedVersion == "1.0.0")
    }

    /// The actor is reentrant: a second download while one waits on the
    /// network would empty the shared work folder under it. It is refused,
    /// and so are installing and discarding until the first one ends.
    @Test func aSecondDownloadIsRefusedWhileOneRuns() async throws {
        let rig = try UpdateRig()
        defer { rig.cleanUp() }
        rig.publish()
        let gate = GatedTransport(rig.transport)
        let updater = Updater(
            feed: rig.feed, keys: rig.keys, running: rig.running, workFolder: rig.work, transport: gate,
            verifier: FakeSigner(), installer: rig.installer)
        guard case .available(let offer) = await updater.check() else { Issue.record("no offer"); return }
        async let first = updater.prepare(offer)
        await gate.downloadStarted()
        #expect(await updater.prepare(offer) == .failure(.inProgress))
        let early = StagedUpdate(offer: offer, app: await updater.stagedURL)
        #expect(await updater.install(early) == .inProgress)
        await updater.discard()
        #expect(FileManager.default.fileExists(atPath: rig.work.path(percentEncoded: false)))
        gate.open()
        let staged = try await first.get()
        #expect(BundleFacts.read(staged.app)?.version == UpdateVersion("1.1.0"))
        #expect(rig.installer.snapshot.extracted == 1)
        // Once it is done, the next step goes ahead.
        #expect(await updater.install(staged) == nil)
        #expect(rig.installedVersion == "1.1.0")
    }

    @Test func checksAreLoggedByCodeOnly() async throws {
        let rig = try UpdateRig()
        defer { rig.cleanUp() }
        rig.publish(key: FakeSigner.key(9))
        let sink = MemoryLogSink()
        let updater = Updater(
            feed: rig.feed, keys: rig.keys, running: rig.running, workFolder: rig.work, transport: rig.transport,
            verifier: FakeSigner(), installer: rig.installer, log: AppLog(sink: sink))
        _ = await updater.check()
        let entries = sink.entries
        #expect(entries.map(\.kind) == ["update_check"])
        #expect(entries.first?.fields["failure"] == .code("badSignature"))
        let text = entries.map { "\($0.fields)" }.joined()
        #expect(!text.contains("github.com"))
    }
}
