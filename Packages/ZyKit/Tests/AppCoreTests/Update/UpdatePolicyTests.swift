import Foundation
import Testing

@testable import AppCore

@Suite struct UpdatePolicyTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func theAutomaticCheckIsOffByDefaultAndRunsAtMostDaily() {
        #expect(AppSettings().checkUpdatesAutomatically == false)
        // Off: never, however long ago.
        #expect(!UpdatePolicy.isDue(.automatic, automatic: false, lastCheck: nil, now: now))
        #expect(!UpdatePolicy.isDue(.automatic, automatic: false, lastCheck: now - 90 * 86_400, now: now))
        // On: the first time, then once a day.
        #expect(UpdatePolicy.isDue(.automatic, automatic: true, lastCheck: nil, now: now))
        #expect(!UpdatePolicy.isDue(.automatic, automatic: true, lastCheck: now - 3600, now: now))
        #expect(!UpdatePolicy.isDue(.automatic, automatic: true, lastCheck: now - 86_399, now: now))
        #expect(UpdatePolicy.isDue(.automatic, automatic: true, lastCheck: now - 86_400, now: now))
        // A clock set back does not block the check for good.
        #expect(UpdatePolicy.isDue(.automatic, automatic: true, lastCheck: now + 3600, now: now))
        // A click always checks.
        #expect(UpdatePolicy.isDue(.user, automatic: false, lastCheck: now, now: now))
    }

    func running(_ version: String, system: SystemVersion = SystemVersion(major: 26)) -> RunningApp {
        RunningApp(
            url: URL(fileURLWithPath: "/Applications/Sample.app"), bundleID: UpdateSamples.bundleID,
            version: UpdateVersion(version)!, system: system)
    }

    @Test func onlyAStrictlyNewerReleaseIsOffered() {
        let manifest = UpdateSamples.manifest()
        let feed = UpdateFeed.github
        #expect(UpdatePolicy.evaluate(manifest, running: running("1.0.0"), feed: feed)
            == .available(UpdateOffer(manifest: manifest, current: UpdateVersion("1.0.0")!)))
        // The same version, or an older one: up to date, never a downgrade.
        #expect(UpdatePolicy.evaluate(manifest, running: running("1.1.0"), feed: feed) == .upToDate)
        #expect(UpdatePolicy.evaluate(manifest, running: running("2.0.0"), feed: feed) == .upToDate)
    }

    @Test func aReleaseForAnotherAppANewerSystemOrAnotherHostIsRefused() {
        let feed = UpdateFeed.github
        let other = UpdateSamples.manifest(UpdateSamples.fields(app: "ai.example.other"))
        #expect(UpdatePolicy.evaluate(other, running: running("1.0.0"), feed: feed) == .failed(.wrongApp))
        let newer = UpdateSamples.manifest(UpdateSamples.fields(minimumSystem: "27.1"))
        #expect(UpdatePolicy.evaluate(newer, running: running("1.0.0"), feed: feed) == .failed(.systemTooOld))
        #expect(
            UpdatePolicy.evaluate(newer, running: running("1.0.0", system: SystemVersion("27.1")!), feed: feed)
                != .failed(.systemTooOld))
        let elsewhere = UpdateSamples.manifest(UpdateSamples.fields(url: "https://downloads.example.com/Sample.zip"))
        #expect(UpdatePolicy.evaluate(elsewhere, running: running("1.0.0"), feed: feed) == .failed(.insecureAddress))
    }

    @Test func theAutomaticCheckOnlyTellsAboutANewVersion() {
        let offer = UpdateOffer(manifest: UpdateSamples.manifest(), current: UpdateVersion("1.0.0")!)
        #expect(UpdatePolicy.next(after: .available(offer), trigger: .automatic, now: now) == .offer(offer))
        #expect(UpdatePolicy.next(after: .upToDate, trigger: .automatic, now: now) == .stayQuiet)
        #expect(UpdatePolicy.next(after: .failed(.network), trigger: .automatic, now: now) == .stayQuiet)
        #expect(UpdatePolicy.next(after: .upToDate, trigger: .user, now: now) == .show(.upToDate(checkedAt: now)))
        #expect(UpdatePolicy.next(after: .failed(.badSignature), trigger: .user, now: now) == .show(.failed(.badSignature)))
    }

    @Test func installingWaitsWhileATaskRuns() {
        #expect(UpdatePolicy.installGate(busy: true) == .taskRunning)
        #expect(UpdatePolicy.installGate(busy: false) == nil)
    }

    @Test func phasesSayWhetherWorkIsUnderWay() {
        let offer = UpdateOffer(manifest: UpdateSamples.manifest(), current: UpdateVersion("1.0.0")!)
        #expect(UpdatePhase.checking.isWorking)
        #expect(UpdatePhase.downloading(offer, fraction: 0.5).isWorking)
        #expect(!UpdatePhase.available(offer).isWorking)
        #expect(UpdatePhase.available(offer).offeredVersion == UpdateVersion("1.1.0"))
        #expect(UpdatePhase.failed(.network).offeredVersion == nil)
    }

    @Test func translocatedCopiesAreRecognised() {
        let moved = RunningApp(
            url: URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/Sample.app"),
            bundleID: UpdateSamples.bundleID, version: UpdateVersion("1.0.0")!)
        #expect(moved.isTranslocated)
        #expect(!running("1.0.0").isTranslocated)
    }
}

@Suite struct UpdateTrustTests {
    let team = UpdateSamples.team
    let id = UpdateSamples.bundleID
    let devID = UpdateSamples.developerID

    func facts(
        valid: Bool = true, identifier: String? = UpdateSamples.bundleID, team: String? = UpdateSamples.team,
        adhoc: Bool = false, anchored: Bool = true, developerID: Bool = true
    ) -> CodeSignatureFacts {
        CodeSignatureFacts(
            valid: valid, identifier: identifier, teamID: team, adhoc: adhoc, appleAnchoredTeam: anchored,
            developerID: developerID)
    }

    func check(_ running: CodeSignatureFacts, _ candidate: CodeSignatureFacts, manifestTeam: String? = nil)
        -> UpdateFailure?
    {
        UpdateTrust.check(running: running, candidate: candidate, manifestTeamID: manifestTeam ?? team, bundleID: id)
    }

    @Test func theSameDeveloperIDTeamIsAccepted() {
        #expect(check(devID, devID) == nil)
        // A team-signed (not Developer ID) running build accepts the same team.
        let development = facts(developerID: false)
        #expect(check(development, development) == nil)
        #expect(check(development, devID) == nil)
    }

    @Test func anotherTeamIsRefused() {
        #expect(check(devID, facts(team: UpdateSamples.otherTeam)) == .wrongTeam)
        // Our team id in a certificate Apple did not issue.
        #expect(check(devID, facts(anchored: false, developerID: false)) == .wrongTeam)
        // Ad hoc, or a Developer ID build replaced by a non-Developer ID one.
        #expect(check(devID, facts(team: nil, adhoc: true, anchored: false, developerID: false)) == .wrongTeam)
        #expect(check(devID, facts(developerID: false)) == .wrongTeam)
        // The signed manifest names another team.
        #expect(check(devID, devID, manifestTeam: UpdateSamples.otherTeam) == .wrongTeam)
    }

    @Test func aBrokenOrForeignSignatureIsRefused() {
        #expect(check(devID, facts(valid: false)) == .signatureBroken)
        #expect(check(devID, .unsigned) == .signatureBroken)
        #expect(check(devID, facts(identifier: "ai.example.other")) == .bundleMismatch)
    }

    @Test func aRunningBuildWithoutATeamCannotVerifyUpdates() {
        #expect(check(facts(team: nil, adhoc: true, anchored: false, developerID: false), devID) == .runningUnsigned)
        #expect(check(facts(anchored: false, developerID: false), devID) == .runningUnsigned)
        #expect(check(facts(valid: false), devID) == .runningUnsigned)
        #expect(check(.unsigned, devID) == .runningUnsigned)
        #expect(UpdateTrust.checkRunning(devID, manifestTeamID: UpdateSamples.otherTeam) == .wrongTeam)
    }

    @Test func theDownloadedBundleMustBeTheNewerPromisedVersion() {
        let manifest = UpdateSamples.manifest()
        let running = RunningApp(
            url: URL(fileURLWithPath: "/Applications/Sample.app"), bundleID: id, version: UpdateVersion("1.0.0")!)
        func candidate(_ bundleID: String, _ version: String) -> UpdateFailure? {
            UpdateTrust.checkCandidate(
                bundle: BundleFacts(bundleID: bundleID, version: UpdateVersion(version)!), signature: devID,
                manifest: manifest, running: running, runningSignature: devID)
        }
        #expect(candidate(id, "1.1.0") == nil)
        #expect(candidate(id, "1.2.0") == .bundleMismatch)
        #expect(candidate("ai.example.other", "1.1.0") == .bundleMismatch)
        #expect(
            UpdateTrust.checkCandidate(
                bundle: nil, signature: devID, manifest: manifest, running: running, runningSignature: devID)
                == .badArchive)
        // A manifest promising an older version than the one running.
        let older = UpdateSamples.manifest(UpdateSamples.fields(version: "0.9.0"))
        #expect(
            UpdateTrust.checkCandidate(
                bundle: BundleFacts(bundleID: id, version: UpdateVersion("0.9.0")!), signature: devID, manifest: older,
                running: running, runningSignature: devID) == .downgrade)
    }
}
