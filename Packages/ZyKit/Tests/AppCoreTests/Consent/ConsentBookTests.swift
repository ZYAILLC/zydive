import AppCore
import Foundation
import Testing

/// Consent is per vendor, address and kinds of content, under a versioned
/// notice, and it lives in the settings.
@Suite struct ConsentBookTests {
    let openAI = try! ServiceAddress("https://api.openai.com/v1")
    let proxy = try! ServiceAddress("https://proxy.example.com/v1")
    let when = Date(timeIntervalSince1970: 1_800_000_000)

    func scope(_ vendor: String = "openai", _ address: ServiceAddress? = nil, _ categories: Set<ConsentCategory> = ConsentCategory.task)
        -> ConsentScope
    {
        ConsentScope(vendor: vendor, address: address ?? openAI, categories: categories)
    }

    @Test func nothingIsGrantedWithoutARecord() {
        #expect(ConsentBook.check(scope(), in: []) == .needed(ConsentNeed(reason: .never, missing: ConsentCategory.task)))
        #expect(ConsentBook.check(scope(categories: []), in: []) == .needed(ConsentNeed(reason: .never, missing: [])),
            "even a request without user content needs the vendor agreed")
    }

    func scope(categories: Set<ConsentCategory>) -> ConsentScope { scope("openai", nil, categories) }

    @Test func aGrantCoversExactlyItsVendorAddressAndCategories() {
        let records = ConsentBook.granting(scope(), to: [], at: when)
        #expect(ConsentBook.check(scope(), in: records) == .granted)
        #expect(ConsentBook.check(scope(categories: [.screenshots]), in: records) == .granted)
        #expect(ConsentBook.check(scope(categories: []), in: records) == .granted)
        #expect(ConsentBook.check(scope("anthropic"), in: records).isGranted == false, "another vendor")
        #expect(ConsentBook.check(scope("openai", proxy), in: records).isGranted == false, "another address")
        #expect(
            ConsentBook.check(scope(categories: [.screenshots, .voice]), in: records)
                == .needed(ConsentNeed(reason: .newCategories, missing: [.voice])),
            "starting to send recordings asks again, for the new kind only")
    }

    @Test func addressesAreComparedInNormalForm() throws {
        let records = ConsentBook.granting(scope(), to: [], at: when)
        let same = try ServiceAddress("https://API.openai.com:443/v1/")
        #expect(ConsentBook.check(scope("openai", same), in: records) == .granted)
        #expect(records.first?.address == "https://api.openai.com/v1")
    }

    @Test func aNewerNoticeAsksAgainAndReplacesTheOldCategories() {
        let old = ConsentBook.granting(scope(), to: [], at: when, noticeVersion: 1)
        #expect(ConsentBook.check(scope(), in: old, noticeVersion: 2) == .needed(ConsentNeed(reason: .outdatedNotice, missing: ConsentCategory.task)))
        let renewed = ConsentBook.granting(scope(categories: [.requestText]), to: old, at: when, noticeVersion: 2)
        #expect(renewed.count == 1)
        #expect(renewed[0].categories == [.requestText], "categories agreed under the old notice do not carry over")
        #expect(renewed[0].noticeVersion == 2)
        #expect(ConsentBook.check(scope(categories: [.screenshots]), in: renewed, noticeVersion: 2).isGranted == false)
        #expect(ConsentBook.check(scope(categories: [.requestText]), in: old, noticeVersion: 1) == .granted)
    }

    @Test func grantingMoreAddsToTheCurrentRecord() {
        var records = ConsentBook.granting(scope(categories: [.requestText]), to: [], at: when)
        records = ConsentBook.granting(scope(categories: [.voice]), to: records, at: when)
        #expect(records.count == 1)
        #expect(records[0].categories == [.requestText, .voice])
    }

    @Test func revokingRemovesOnlyThatVendorOrAddress() {
        var records = ConsentBook.granting(scope(), to: [], at: when)
        records = ConsentBook.granting(scope("openai", proxy), to: records, at: when)
        records = ConsentBook.granting(scope("anthropic"), to: records, at: when)
        let oneAddress = ConsentBook.revoking(vendor: "openai", address: proxy, from: records)
        #expect(oneAddress.count == 2)
        #expect(ConsentBook.check(scope(), in: oneAddress) == .granted)
        let vendor = ConsentBook.revoking(vendor: "openai", from: records)
        #expect(vendor.map(\.vendor) == ["anthropic"])
    }

    @Test func consentsLiveInTheSettingsAndSurviveARestart() {
        let backend = MemorySettingsBackend()
        let store = ConsentStore(settings: SettingsStore(backend: backend), now: { Date(timeIntervalSince1970: 1_800_000_000) })
        #expect(store.check(scope()).isGranted == false)
        store.grant(scope())
        let again = ConsentStore(settings: SettingsStore(backend: backend))
        #expect(again.check(scope()) == .granted)
        #expect(again.records.first?.agreedAt == when)
        #expect(again.records.first?.noticeVersion == ConsentNotice.version)
        again.revoke(vendor: "openai")
        #expect(ConsentStore(settings: SettingsStore(backend: backend)).check(scope()).isGranted == false)
    }

    @Test func deletingAllLocalDataForgetsConsents() {
        let settings = SettingsStore(backend: MemorySettingsBackend())
        let store = ConsentStore(settings: settings)
        store.grant(scope())
        settings.eraseAll()
        #expect(store.check(scope()).isGranted == false)
    }

    @Test func aRecordFromBeforeCategoriesCoversNoUserContent() throws {
        let stored = """
            {"version":1,"settings":{"consents":[{"vendor":"openai","address":"https://api.openai.com/v1","noticeVersion":1,"agreedAt":0}]}}
            """
        let backend = MemorySettingsBackend([SettingsCodec.defaultsKey: Data(stored.utf8)])
        let store = ConsentStore(settings: SettingsStore(backend: backend))
        #expect(store.records.count == 1)
        #expect(store.check(scope(categories: [])) == .granted)
        #expect(store.check(scope()) == .needed(ConsentNeed(reason: .newCategories, missing: ConsentCategory.task)))
    }

    @Test func unknownCategoriesFromANewerBuildAreNotTrusted() throws {
        let stored = """
            {"version":1,"settings":{"consents":[{"vendor":"openai","address":"https://api.openai.com/v1","categories":["screenshots","telepathy"],"noticeVersion":1,"agreedAt":0}]}}
            """
        let backend = MemorySettingsBackend([SettingsCodec.defaultsKey: Data(stored.utf8)])
        let store = ConsentStore(settings: SettingsStore(backend: backend))
        #expect(store.records.first?.categories == [.screenshots])
    }

    @Test func storedCategoriesAreSortedSoTheSameConsentStoresTheSame() throws {
        let a = ConsentRecord(vendor: "v", address: "https://a.example", categories: [.voice, .requestText, .screenshots], noticeVersion: 1, agreedAt: when)
        let b = ConsentRecord(vendor: "v", address: "https://a.example", categories: [.screenshots, .voice, .requestText], noticeVersion: 1, agreedAt: when)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let ja = String(decoding: try encoder.encode(a), as: UTF8.self)
        #expect(ja == String(decoding: try encoder.encode(b), as: UTF8.self))
        #expect(ja.contains("[\"request_text\",\"screenshots\",\"voice\"]"))
    }
}
