import Testing
@testable import KoeBridge
import KoeBridgeCore

@Test
func networkGetsOfflineWording() {
    let message = VocabularySyncBarPolicy.pendingMessage(lastErrorClass: .network, pendingCount: 3)
    let expected = AmiVoiceVocabularyManagementCopy.syncBarPending(3)
    let containsOffline = message.contains("オフライン")

    #expect(message == expected)
    #expect(containsOffline)
}

@Test(
    "Non-network classes get neutral wording",
    arguments: [
        ("authenticationMissing", AmiVoiceDictionarySyncErrorClass.authenticationMissing),
        ("authenticationRejected", AmiVoiceDictionarySyncErrorClass.authenticationRejected),
        ("validation", AmiVoiceDictionarySyncErrorClass.validation),
        ("timeout", AmiVoiceDictionarySyncErrorClass.timeout),
        ("server", AmiVoiceDictionarySyncErrorClass.server),
        ("capExceeded", AmiVoiceDictionarySyncErrorClass.capExceeded),
        ("profileMissing", AmiVoiceDictionarySyncErrorClass.profileMissing),
        ("store", AmiVoiceDictionarySyncErrorClass.store),
        ("unknown", AmiVoiceDictionarySyncErrorClass.unknown)
    ]
)
func nonNetworkClassesGetNeutralWording(
    _ errorClassName: String,
    _ errorClass: AmiVoiceDictionarySyncErrorClass
) {
    let message = VocabularySyncBarPolicy.pendingMessage(lastErrorClass: errorClass, pendingCount: 2)
    let expected = AmiVoiceVocabularyManagementCopy.syncBarPendingNeutral(2)
    let containsOffline = message.contains("オフライン")
    let containsResync = message.contains("再同期します")

    #expect(message == expected, "error class: \(errorClassName)")
    #expect(!containsOffline, "error class: \(errorClassName)")
    #expect(!containsResync, "error class: \(errorClassName)")
}

@Test
func nilErrorClassGetsNeutralWording() {
    let message = VocabularySyncBarPolicy.pendingMessage(lastErrorClass: nil, pendingCount: 1)
    let expected = AmiVoiceVocabularyManagementCopy.syncBarPendingNeutral(1)

    #expect(message == expected)
    #expect(!message.contains("オフライン"))
    #expect(!message.contains("再同期します"))
}

@Test
func operationToastSuccess() {
    let message = VocabularySyncBarPolicy.operationToast(
        succeeded: true,
        successMessage: "ok",
        failureMessage: "ng"
    )

    #expect(message == "ok")
}

@Test
func operationToastFailureNeverSuccess() {
    let message = VocabularySyncBarPolicy.operationToast(
        succeeded: false,
        successMessage: "ok",
        failureMessage: "ng"
    )

    #expect(message == "ng")
}
