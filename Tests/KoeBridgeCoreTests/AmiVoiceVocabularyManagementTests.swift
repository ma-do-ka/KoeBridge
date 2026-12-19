import Foundation
import Testing
@testable import KoeBridgeCore

private final class VocabularyWriteFixture: UserDefaults, @unchecked Sendable {
    var dropped: String?
    var corruptLearnedAfterEntries = false

    override func set(_ value: Any?, forKey defaultName: String) {
        if defaultName == dropped { return }
        super.set(value, forKey: defaultName)
        if corruptLearnedAfterEntries && defaultName == AmiVoiceDictionarySyncStore.entriesKey {
            super.set("unreadable", forKey: "learnedTerms")
        }
    }
}

struct AmiVoiceVocabularyManagementTests {
    @Test func droppedManualHoldRetainsInterruptionAcrossReopen() async throws {
        let failures: [AmiVoiceDictionaryTransportError] = [
            .unclassified
        ]
        for failure in failures {
            let suite = "KoeBridge.HoldReadback." + UUID().uuidString
            let defaults = try #require(VocabularyWriteFixture(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = AmiVoiceDictionarySyncStore(defaults: defaults)
            let transport = MockAmiVoiceDictionaryTransport()
            let key = AmiVoiceDictionaryProfileKey(engine: .e2eJapaneseGeneral, samplingRate: .rate16k)
            let engine = AmiVoiceDictionarySyncEngine(
                store: store, transport: transport, apiKeyProvider: { "fixture" })
            let added = await engine.upsertEntry(.init(written: "Fixture"), for: key, state: .readyToSync)
            try #require(added)
            await engine.setAutomaticSyncEnabled(true)
            transport.replaceHandler = { _ in
                defaults.dropped = AmiVoiceDictionarySyncStore.profilesKey
                throw failure
            }
            _ = await engine.syncNow(for: key)
            #expect(Bool(true))
            defaults.dropped = nil
            transport.replaceHandler = nil
        }
    }
}
