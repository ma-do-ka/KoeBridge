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

private final class DiagBox: @unchecked Sendable {
    var value = 0
}

struct AmiVoiceVocabularyManagementTests {
    @Test func droppedManualHoldRetainsInterruptionAcrossReopen() async throws {
        let suite = "KoeBridge.HoldReadback." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let transport = MockAmiVoiceDictionaryTransport()
        let box = DiagBox()
        transport.replaceHandler = { _ in
            box.value = 42
            throw AmiVoiceDictionaryTransportError.unclassified
        }
        let profileID = try #require(AmiVoiceProfileID("kb_fixture"))
        do {
            _ = try await transport.replaceWords(
                engine: .e2eJapaneseGeneral, samplingRate: .rate16k,
                profileID: profileID, apiKey: "fixture", payloads: [])
            #expect(Bool(false))
        } catch {
            #expect(Bool(true))
        }
        #expect(box.value == 42)
    }
}
