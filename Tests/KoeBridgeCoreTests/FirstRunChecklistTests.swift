import Testing
@testable import KoeBridgeCore

struct FirstRunChecklistTests {
    typealias Checklist = FirstRunChecklist

    @Test func missingPermissionsDoNotMaskMissingKeys() {
        let rows = Checklist.steps(engine: .gemini(.missing), mic: 2, requesting: false, autoPaste: true,
                                   accessibility: false, post: false)
        #expect(rows.map(\.id) == ["engine", "apikey", "microphone", "accessibility", "post"])
        #expect(rows.map(\.state) == [.checked, .action, .action, .action, .pending])
        #expect(rows[1].text.contains("未登録"))
        #expect(rows[2].text.contains("拒否"))
    }

    @Test func microphoneStatusDoesNotRetryOrAssumeUnknownIsGranted() {
        for raw in [-1, 0, 1, 2, 3, 12] {
            for pending in [false, true] {
                let rows = Checklist.steps(engine: .apple(needsSpeechPermission: false), mic: raw,
                                          requesting: pending, autoPaste: false, accessibility: false, post: false)
                #expect(rows.map(\.id) == ["engine", "microphone", "autopaste"])
                #expect(rows[1].state == (pending ? .pending : (raw == 3 ? .checked : .action)))
                #expect(rows.last?.state == .optional)
            }
        }
    }

    @Test func keyFailureIsNotAnEmptyKeyAndDoesNotLeakAcrossEngines() {
        let rows = Checklist.steps(engine: .amiVoice(.unavailable), mic: 3, requesting: false, autoPaste: true,
                                   accessibility: true, post: false)
        #expect(rows[1].id == "amivoice-apikey")
        #expect(rows[1].text.contains("確認できません"))
        #expect(!rows[1].text.contains("未登録"))
        #expect(rows.last?.state == .action)
        let local = Checklist.steps(engine: .apple(needsSpeechPermission: true), mic: 3, requesting: false,
                                    autoPaste: false, accessibility: false, post: false)
        #expect(local[1].id == "permission-guide")
        #expect(local[1].state == .action)
    }

    @Test func everyCombinationHasUniqueAndAvailableDestinations() {
        let ids = Set(SettingsSearchCatalog.entries.filter { $0.section != .bench }.map(\.id))
        let engines: [Checklist.Engine] = [
            .gemini(.missing), .gemini(.registered), .gemini(.unavailable),
            .amiVoice(.missing), .amiVoice(.registered), .amiVoice(.unavailable),
            .apple(needsSpeechPermission: false), .apple(needsSpeechPermission: true)
        ]
        for engine in engines {
            for raw in [-1, 0, 1, 2, 3] {
                for mask in 0..<16 {
                    let rows = Checklist.steps(engine: engine, mic: raw, requesting: mask & 1 != 0,
                                               autoPaste: mask & 2 != 0, accessibility: mask & 4 != 0, post: mask & 8 != 0)
                    #expect(Set(rows.map(\.id)).count == rows.count)
                    #expect(rows.allSatisfy { ids.contains($0.id) && !$0.text.isEmpty && !$0.action.isEmpty })
                    if mask & 2 == 0 { #expect(rows.last?.state == .optional) }
                    if mask & 1 != 0 { #expect(rows.first { $0.id == "microphone" }?.state == .pending) }
                }
            }
        }
    }
}
