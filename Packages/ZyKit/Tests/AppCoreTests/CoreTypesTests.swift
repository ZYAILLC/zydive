import AppCore
import Foundation
import Testing

@Suite struct PixelRectTests {
    @Test func negativeSizesBecomeEmpty() {
        let r = PixelRect(x: 5, y: 5, width: -3, height: 4)
        #expect(r.isEmpty)
        #expect(r.area == 0)
        #expect(!r.contains(x: 5, y: 5))
    }

    @Test func containsIsHalfOpen() {
        let r = PixelRect(x: 10, y: 20, width: 5, height: 5)
        #expect(r.contains(x: 10, y: 20))
        #expect(r.contains(x: 14, y: 24))
        #expect(!r.contains(x: 15, y: 24))
        #expect(!r.contains(x: 14, y: 25))
    }

    @Test func intersectionAndUnion() {
        let a = PixelRect(x: 0, y: 0, width: 10, height: 10)
        let b = PixelRect(x: 5, y: 5, width: 10, height: 10)
        #expect(a.intersection(b) == PixelRect(x: 5, y: 5, width: 5, height: 5))
        #expect(a.intersection(PixelRect(x: 10, y: 0, width: 5, height: 5)) == nil)  // touching edges do not overlap
        #expect(a.union(b) == PixelRect(x: 0, y: 0, width: 15, height: 15))
        #expect(a.union(PixelRect(x: 100, y: 100, width: 0, height: 0)) == a)
    }

    @Test func expandedIsClippedToTheFrame() {
        let frame = PixelRect(x: 0, y: 0, width: 100, height: 50)
        let r = PixelRect(x: 2, y: 40, width: 10, height: 5).expanded(by: 48, within: frame)
        #expect(r == PixelRect(x: 0, y: 0, width: 60, height: 50))
    }
}

@Suite struct StateAndOriginTests {
    @Test func onlyStartingAndWorkingTreatUserInputAsTakeover() {
        let takeover = TaskState.allCases.filter(\.userInputMeansTakeover)
        #expect(Set(takeover) == [.starting, .working])
    }

    @Test func terminalStates() {
        #expect(Set(TaskState.allCases.filter(\.isTerminal)) == [.done, .unverified, .failed, .stopped])
    }

    @Test func externalOriginsAreNotTheUser() {
        #expect(!RequestOrigin.user.isExternal)
        #expect(!RequestOrigin.routine.isExternal)
        #expect(RequestOrigin.externalTool(name: "user").isExternal)
        #expect(RequestOrigin.agy.isExternal)
        #expect(RequestOrigin.liveModel.isExternal)
    }

    @Test func onlyBackgroundAndTakeoverPerformInput() {
        #expect(Set(RunMode.allCases.filter(\.performsInput)) == [.background, .takeover])
    }

    @Test func judgeScoresAreClampedToZeroOne() {
        #expect(JudgeAnswer(score: 1.7).score == 1)
        #expect(JudgeAnswer(score: -0.2).score == 0)
    }

    @Test func failureCodesKeepTheirLoggedNames() {
        #expect(FailureCode.staleTarget.rawValue == "stale_target")
        #expect(Set(FailureCode.allCases.map(\.rawValue)).count == FailureCode.allCases.count)
    }
}

@Suite struct BrandTests {
    @Test func dataAndLogFoldersUseTheDevelopmentName() {
        let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
        #expect(Brand.dataDirectory(home: home).path == "/Users/someone/Library/Application Support/zydive-dev")
        #expect(Brand.logDirectory(home: home).path == "/Users/someone/Library/Logs/zydive-dev")
    }

    @Test func helperIdentifiersAreScopedUnderTheAppIdentifier() {
        #expect(Brand.helperBundleID.hasPrefix(Brand.bundleID + "."))
        #expect(Brand.fixtureBundleID.hasPrefix(Brand.bundleID + "."))
    }
}
