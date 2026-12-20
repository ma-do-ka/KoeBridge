import Foundation
import Testing
@testable import KoeBridgeCore

/// Indirection for the write-drop switch used mid-flight. The transport
/// handler must not capture the UserDefaults fixture itself: on the CI
/// toolchain the test process dies whenever a handler touches the
/// UserDefaults instance (empirically bisected 2026-12-19, Track F).
/// The handler flips the switch through this box instead, and the
/// fixture's set override consults it.
private final class VocabularyWriteDropSwitch: @unchecked Sendable {
    var droppedKey: String?
}

private final class VocabularyWriteFixture: UserDefaults, @unchecked Sendable {
    var dropped: String?
    var dropSwitch: VocabularyWriteDropSwitch?
    var corruptLearnedAfterEntries = false

    override func set(_ value: Any?, forKey defaultName: String) {
        if defaultName == dropped || defaultName == dropSwitch?.droppedKey { return }
        super.set(value, forKey: defaultName)
        if corruptLearnedAfterEntries && defaultName == AmiVoiceDictionarySyncStore.entriesKey {
            super.set("unreadable", forKey: "learnedTerms")
        }
    }
}

struct AmiVoiceVocabularyManagementTests {
    @Test func deletionReadsBothStoresAndBlocksRemoteOnPartialWrite() async throws {
        for enabled in [false, true] {
            for mode in 0...4 {
                let suite = "KoeBridge.LocalReceipt." + UUID().uuidString
                let defaults = try #require(VocabularyWriteFixture(suiteName: suite))
                defer { defaults.removePersistentDomain(forName: suite) }
                let store = AmiVoiceDictionarySyncStore(defaults: defaults)
                let term = LearnedTerm(term: "Fixture", originalFragment: "Fixture")
                var learned = SettingsArray<LearnedTerm>("learnedTerms", defaults: defaults)
                #expect({ learned.save([term]) }())
                #expect(store.saveEntries([AmiVoiceDictionaryEntry(id: term.id, written: "Fixture")]))
                let transport = MockAmiVoiceDictionaryTransport()
                let engine = AmiVoiceDictionarySyncEngine(
                    store: store, transport: transport, apiKeyProvider: { "fixture-key" })
                let management = AmiVoiceVocabularyManagement(
                    store: store, engine: engine,
                    monitor: AmiVoiceDictionarySyncMonitor(store: store, engine: engine),
                    consentStore: AmiVoiceDictionarySyncConsentStore(defaults: defaults))
                store.automaticSyncEnabled = enabled
                switch mode {
                case 1: defaults.dropped = "learnedTerms"
                case 2: defaults.dropped = AmiVoiceDictionarySyncStore.entriesKey
                case 3: defaults.corruptLearnedAfterEntries = true
                case 4: defaults.dropped = AmiVoiceDictionarySyncStore.vocabularyReceiptKey
                default: break
                }
                let result = await management.deleteEntry(id: term.id, for: key)
                let reopened = AmiVoiceDictionarySyncStore(defaults: defaults)
                if mode == 0 {
                    #expect(result.kind == (enabled ? .success : .disabled))
                    #expect(store.vocabularySaveReceipt == .verified)
                    #expect(reopened.vocabularySaveReceipt == .noRecord)
                    #expect(reopened.loadEntries().isEmpty)
                    #expect(SettingsArray<LearnedTerm>("learnedTerms", defaults: defaults).rows.isEmpty)
                } else {
                    #expect(result.kind == .storeFailure)
                    #expect(transport.calls.isEmpty)
                    #expect(management.localDeletionWarning != nil)
                    if mode == 1 { #expect(reopened.vocabularySaveReceipt == .neitherVerified) }
                    if mode == 2 { #expect(reopened.vocabularySaveReceipt == .learnedOnly) }
                    if mode == 3 { #expect(reopened.vocabularySaveReceipt == .entriesOnly) }
                    if mode != 3 { #expect(reopened.loadEntries().count == 1) }
                }
            }
        }
    }

    @Test func droppedManualHoldRetainsInterruptionAcrossReopen() async throws {
        let failures: [AmiVoiceDictionaryTransportError] = [
            .unclassified, .malformedResponse, .limitExceeded, .invalidRequest,
            .temporary(.cancelled), .temporary(.unexpectedStatus(302))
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
            let dropSwitch = VocabularyWriteDropSwitch()
            defaults.dropSwitch = dropSwitch
            transport.replaceHandler = { _ in
                dropSwitch.droppedKey = AmiVoiceDictionarySyncStore.profilesKey
                throw failure
            }
            #expect(await engine.syncNow(for: key).kind == .storeFailure)
            let ticket = try #require(store.pendingReflection(key))
            dropSwitch.droppedKey = nil
            transport.replaceHandler = nil
            let reopened = AmiVoiceDictionarySyncStore(defaults: defaults)
            let next = AmiVoiceDictionarySyncEngine(
                store: reopened, transport: transport, apiKeyProvider: { "fixture" })
            #expect(reopened.showsInterruptedReflection(key))
            #expect(await next.performLaunchConsistencyPass(for: key).kind == .storeFailure)
            #expect(await next.syncNow(for: key, trigger: .retry).kind == .storeFailure)
            #expect(reopened.pendingReflection(key) == ticket)
            #expect(transport.calls.map(\.method) == ["POST"])
        }
    }

    @Test func oldMissingAndUnreadableReceiptsDoNotImplySuccess() throws {
        let suite = "KoeBridge.LocalReceipt." + UUID().uuidString
        let (defaults, store, _, _, _, _) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(store.vocabularySaveReceipt == .noRecord)
        for raw in ["interrupted", "verified", "not-a-receipt"] {
            defaults.set(raw, forKey: AmiVoiceDictionarySyncStore.vocabularyReceiptKey)
            #expect(store.vocabularySaveReceipt == .interrupted)
        }
        defaults.set("unreadable", forKey: "learnedTerms")
        #expect(!store.removeVocabularyEntries(nil))
        #expect(defaults.string(forKey: "learnedTerms") == "unreadable")
        #expect(store.vocabularySaveReceipt == .interrupted)
    }

    private func makeManagement(
        suite: String
    ) throws -> (
        defaults: UserDefaults,
        store: AmiVoiceDictionarySyncStore,
        transport: MockAmiVoiceDictionaryTransport,
        engine: AmiVoiceDictionarySyncEngine,
        monitor: AmiVoiceDictionarySyncMonitor,
        management: AmiVoiceVocabularyManagement
    ) {
        let defaults = try #require(UserDefaults(suiteName: suite))
        let store = AmiVoiceDictionarySyncStore(defaults: defaults)
        let transport = MockAmiVoiceDictionaryTransport()
        let engine = AmiVoiceDictionarySyncEngine(
            store: store, transport: transport, apiKeyProvider: { "fixture-key" }
        )
        let monitor = AmiVoiceDictionarySyncMonitor(store: store, engine: engine)
        let management = AmiVoiceVocabularyManagement(
            store: store,
            engine: engine,
            monitor: monitor,
            consentStore: AmiVoiceDictionarySyncConsentStore(defaults: defaults)
        )
        return (defaults, store, transport, engine, monitor, management)
    }

    /// Mirrors `VoiceController.applyVocabularySyncPlan`: a reconcile plan is
    /// applied through the engine's public transitions/upserts in this order.
    private func apply(
        _ plan: VocabularySyncCoordinator.Plan,
        to engine: AmiVoiceDictionarySyncEngine,
        for key: AmiVoiceDictionaryProfileKey
    ) async {
        for id in plan.ignoredIDs {
            _ = await engine.transitionEntry(id: id, for: key, to: .ignored)
        }
        for id in plan.archivedIDs {
            _ = await engine.transitionEntry(id: id, for: key, to: .archived)
        }
        for entry in plan.pendingUpserts {
            _ = await engine.upsertEntry(entry, for: key, state: .pendingReview)
        }
        for entry in plan.readyUpserts {
            _ = await engine.upsertEntry(entry, for: key, state: .readyToSync)
        }
    }

    private let key = AmiVoiceDictionaryProfileKey(
        engine: .hybridJapaneseConversation, samplingRate: .rate16k
    )

    @Test func consentGateRequiresRecordedConsentAndPersistsAcrossRelaunch() async throws {
        let suite = "KoeBridge.AmiVoiceVocabMgmt." + UUID().uuidString
        let (defaults, store, transport, _, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        // Decline path: no record is written, the feature stays OFF, and the
        // management surface never reaches the transport.
        #expect(!management.hasRecordedSyncConsent)
        #expect(!store.automaticSyncEnabled)
        let declinedSync = await management.syncNow(for: key)
        #expect(declinedSync.kind == .disabled)
        #expect(transport.calls.isEmpty)

        // Agree path: the record persists the shown copy identifier and a date.
        let consent = management.recordSyncConsent()
        #expect(consent.copyIdentifier == AmiVoiceVocabularyManagementCopy.consentCopyIdentifier)
        #expect(management.hasRecordedSyncConsent)
        // Recording consent alone never enables the feature.
        #expect(!store.automaticSyncEnabled)

        // Round-trip through a fresh store instance ("relaunch").
        let reloaded = AmiVoiceDictionarySyncConsentStore(defaults: defaults)
        let persisted = try #require(reloaded.recordedConsent)
        #expect(persisted.copyIdentifier == consent.copyIdentifier)
        #expect(abs(persisted.consentedAt.timeIntervalSince(consent.consentedAt)) < 0.001)

        // A corrupt record fails safe to "no consent" — the panel shows again.
        defaults.set(Data("not-json".utf8), forKey: AmiVoiceDictionarySyncConsentStore.consentKey)
        #expect(reloaded.recordedConsent == nil)
    }

    @Test func offInertnessProducesZeroTransportCallsAcrossSurfaces() async throws {
        let suite = "KoeBridge.AmiVoiceVocabMgmt." + UUID().uuidString
        let (defaults, store, transport, _, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        var local = AmiVoiceDictionaryEntry(written: "KoeBridge", isProtected: true)
        local.updateEngineState(for: key) { $0.state = .ignored }
        #expect(store.saveEntries([local]))

        // Every display surface reads the local store only.
        #expect(management.rows(for: key, filter: .all, query: "").count == 1)
        #expect(management.summary(for: key).totalCount == 1)
        #expect(management.snapshotHistory(for: key).isEmpty)

        // Local edits save with the sync outcome reporting .disabled.
        let saveOutcome = await management.saveManualEntry(
            id: nil, written: "アストラ", spoken: "あすとら", className: nil,
            mode: .sync, for: key
        )
        #expect(saveOutcome.saved)
        #expect(saveOutcome.syncOutcome?.kind == .disabled)

        let entryID = try #require(saveOutcome.entryID)
        let deleteOutcome = await management.deleteEntry(id: entryID, for: key)
        #expect(deleteOutcome.kind == .disabled)

        // Delete-all with sync OFF is local-only by construction.
        let allOutcomes = await management.deleteAll(scope: .localAndServer, currentKey: key)
        #expect(allOutcomes[key]?.kind == .disabled)
        #expect(store.loadEntries().isEmpty)
        #expect(transport.calls.isEmpty)
    }

    @Test func deleteConflictCommitsNeitherSourceNorServerAndCanRetry() async throws {
        for all in [false, true] {
            let suite = "KoeBridge.Deletion." + UUID().uuidString
            let (defaults, store, transport, _, _, management) = try makeManagement(suite: suite)
            defer { defaults.removePersistentDomain(forName: suite) }
            let row = AmiVoiceDictionaryEntry(written: "fixture")
            let external = AmiVoiceDictionarySyncStore(defaults: defaults)
            #expect(external.saveEntries([row]))
            store.automaticSyncEnabled = true
            let outcome = all
                ? await management.deleteAll(scope: .localAndServer, currentKey: key)[key]?.kind
                : await management.deleteEntry(id: row.id, for: key).kind
            #expect(outcome == .storeFailure && transport.calls.isEmpty)
            #expect(store.automaticSyncEnabled && store.loadEntries().map(\.id) == [row.id])
            store.automaticSyncEnabled = false
            let retried = await management.deleteEntry(id: row.id, for: key)
            #expect(retried.kind == .disabled && store.loadEntries().isEmpty)
        }
    }

    @Test func learnedStoreConflictRestoresDeletedRows() throws {
        let suite = "KoeBridge.LearnedDeletion." + UUID().uuidString
        let (defaults, store, _, _, _, _) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        var learned = SettingsArray<LearnedTerm>("learnedTerms", defaults: defaults)
        let row = AmiVoiceDictionaryEntry(written: "fixture")
        #expect(store.saveEntries([row]))
        defaults.set(Data("[]".utf8), forKey: "learnedTerms")
        #expect(!store.removeVocabularyEntries([row.id], learnedTerms: &learned))
        #expect(AmiVoiceDictionarySyncStore(defaults: defaults).loadEntries().map(\.id) == [row.id])
        #expect(store.removeVocabularyEntries([row.id], learnedTerms: &learned))
    }

    @Test func approveReviewEntryMovesToSyncableAndFiresImmediateSync() async throws {
        let suite = "KoeBridge.AmiVoiceVocabMgmt." + UUID().uuidString
        let (defaults, store, transport, engine, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let entryID = UUID()
        // Seed while OFF so no debounced sync fires before the action.
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: entryID, written: "霧峰システム", spoken: "きりみねしすてむ"),
            for: key, state: .pendingReview
        ))
        await engine.setAutomaticSyncEnabled(true)
        transport.resetCalls()

        let approved = await management.approveReviewEntry(id: entryID, reading: "きりみねしすてむ", for: key)
        #expect(approved)
        // The approval fired B-1's immediate user-action sync and the entry
        // landed on the server set.
        #expect(transport.calls.contains { $0.method == "POST" })
        let rows = await engine.entries()
        let row = try #require(rows.first { $0.id == entryID })
        #expect(row.isProtected)
        #expect(row.engineState(for: key)?.state == .autoSynced)
        // The approval also armed the monitor's manual-edit bookkeeping.
        #expect(store.loadMonitoringRecords().first { $0.entryID == entryID }?.lastManualEditAt != nil)
    }

    @Test func rejectReviewEntryMovesToTerminalIgnoredState() async throws {
        let suite = "KoeBridge.AmiVoiceVocabMgmt." + UUID().uuidString
        let (defaults, _, transport, engine, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let entryID = UUID()
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: entryID, written: "霧峰システム", spoken: "きりみねしすてむ"),
            for: key, state: .pendingReview
        ))
        await engine.setAutomaticSyncEnabled(true)

        let rejected = await management.rejectReviewEntry(id: entryID, for: key)
        #expect(rejected)
        var rows = await engine.entries()
        #expect(rows.first { $0.id == entryID }?.engineState(for: key)?.state == .ignored)

        // The ignored state is terminal: a follow-up sync neither re-adds nor
        // auto-revives the entry.
        _ = await management.syncNow(for: key)
        rows = await engine.entries()
        #expect(rows.first { $0.id == entryID }?.engineState(for: key)?.state == .ignored)
        #expect(transport.calls
            .filter { $0.method == "POST" }
            .allSatisfy { !$0.payloads.contains { $0.written == "霧峰システム" } })
    }

    @Test func manualEditResetsMonitoringCountersAndFiresImmediateSync() async throws {
        let suite = "KoeBridge.AmiVoiceVocabMgmt." + UUID().uuidString
        let (defaults, store, transport, engine, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let entryID = UUID()
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: entryID, written: "霧峰システム", spoken: "きりみねしすてむ"),
            for: key, state: .readyToSync
        ))
        #expect(store.saveMonitoringRecords([AmiVoiceDictionaryMonitoringRecord(
            entryID: entryID,
            profileKey: key,
            reCorrectionTimestamps: [Date()],
            reverseCorrectionTimestamps: [Date(), Date()]
        )]))
        await engine.setAutomaticSyncEnabled(true)
        transport.resetCalls()

        let outcome = await management.saveManualEntry(
            id: entryID, written: "霧峰システム", spoken: "きりみねしすてむ",
            className: nil, mode: .sync, for: key
        )
        #expect(outcome.saved)
        #expect(transport.calls.contains { $0.method == "POST" })
        let record = try #require(store.loadMonitoringRecords().first { $0.entryID == entryID })
        #expect(record.reCorrectionTimestamps.isEmpty)
        #expect(record.reverseCorrectionTimestamps.isEmpty)
        #expect(record.lastManualEditAt != nil)
        // A manual save always marks the entry protected.
        let rows = await engine.entries()
        #expect(rows.first { $0.id == entryID }?.isProtected == true)
    }

    @Test func deleteAllWithSyncOnSendsEmptyArrayPerProfileAndTurnsSyncOff() async throws {
        let suite = "KoeBridge.AmiVoiceVocabMgmt." + UUID().uuidString
        let (defaults, store, transport, engine, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(written: "霧峰システム", spoken: "きりみねしすてむ"),
            for: key, state: .readyToSync
        ))
        await engine.setAutomaticSyncEnabled(true)
        let initial = await engine.syncNow(for: key)
        #expect(initial.kind == .success)
        transport.resetCalls()

        let outcomes = await management.deleteAll(scope: .serverOnly, currentKey: key)
        #expect(outcomes[key]?.kind == .success)
        // Every configured profile received the empty-array overwrite.
        let posts = transport.calls.filter { $0.method == "POST" }
        #expect(posts.contains { $0.payloads.isEmpty })
        // The copy promises automatic sync turns OFF afterwards.
        #expect(!store.automaticSyncEnabled)
        // .serverOnly keeps the local rows.
        #expect(store.loadEntries().count == 1)

        // .localAndServer also clears the local list.
        await engine.setAutomaticSyncEnabled(true)
        transport.resetCalls()
        _ = await management.deleteAll(scope: .localAndServer, currentKey: key)
        #expect(store.loadEntries().isEmpty)
        #expect(transport.calls.filter { $0.method == "POST" }.contains { $0.payloads.isEmpty })
    }

    @Test func deleteAllWithSyncOffSendsNothingAndClearsOnlyLocal() async throws {
        let suite = "KoeBridge.AmiVoiceVocabMgmt." + UUID().uuidString
        let (defaults, store, transport, engine, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(written: "霧峰システム", spoken: "きりみねしすてむ"),
            for: key, state: .readyToSync
        ))

        let outcomes = await management.deleteAll(scope: .localAndServer, currentKey: key)
        #expect(outcomes[key]?.kind == .disabled)
        #expect(store.loadEntries().isEmpty)
        #expect(transport.calls.isEmpty)
    }

    @Test func listSortsProtectedFirstThenNewestAndFiltersByState() throws {
        let suite = "KoeBridge.AmiVoiceVocabMgmt." + UUID().uuidString
        let (defaults, store, _, _, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        var protectedOld = AmiVoiceDictionaryEntry(
            written: "ProtectedOld", isProtected: true,
            createdAt: Date(timeIntervalSince1970: 1_000)
        )
        protectedOld.updateEngineState(for: key) { $0.state = .autoSynced }
        var plainNew = AmiVoiceDictionaryEntry(
            written: "PlainNew", createdAt: Date(timeIntervalSince1970: 3_000)
        )
        plainNew.updateEngineState(for: key) { $0.state = .autoSynced }
        var plainOld = AmiVoiceDictionaryEntry(
            written: "PlainOld", createdAt: Date(timeIntervalSince1970: 2_000)
        )
        plainOld.updateEngineState(for: key) { $0.state = .pendingReview }
        #expect(store.saveEntries([protectedOld, plainNew, plainOld]))

        let rows = management.rows(for: key, filter: .all, query: "")
        #expect(rows.map(\.entry.written) == ["ProtectedOld", "PlainNew", "PlainOld"])
        #expect(management.rows(for: key, filter: .pendingReview, query: "")
            .map(\.entry.written) == ["PlainOld"])
        #expect(management.rows(for: key, filter: .all, query: "plainnew")
            .map(\.entry.written) == ["PlainNew"])
    }

    @Test func summaryFlagsSoftAndHardCapsAtTheirThresholds() throws {
        let suite = "KoeBridge.AmiVoiceVocabMgmt." + UUID().uuidString
        let (defaults, store, _, _, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        func seededEntries(_ count: Int) -> [AmiVoiceDictionaryEntry] {
            (0..<count).map { index in
                var entry = AmiVoiceDictionaryEntry(written: "Word\(index)")
                entry.updateEngineState(for: key) { $0.state = .autoSynced }
                return entry
            }
        }
        #expect(store.saveEntries(seededEntries(AmiVoiceDictionarySyncPolicy.softEntryLimit - 1)))
        var summary = management.summary(for: key)
        #expect(!summary.softCapExceeded)
        #expect(!summary.hardCapReached)

        #expect(store.saveEntries(seededEntries(AmiVoiceDictionarySyncPolicy.softEntryLimit)))
        summary = management.summary(for: key)
        #expect(summary.softCapExceeded)
        #expect(!summary.hardCapReached)

        #expect(store.saveEntries(seededEntries(AmiVoiceDictionarySyncPolicy.hardEntryLimit)))
        summary = management.summary(for: key)
        #expect(summary.softCapExceeded)
        #expect(summary.hardCapReached)
        #expect(summary.syncedCount == AmiVoiceDictionarySyncPolicy.hardEntryLimit)
    }

    @Test func emptyAndFilteredListsDriveBothEmptyStates() throws {
        let suite = "KoeBridge.AmiVoiceVocabMgmt." + UUID().uuidString
        let (defaults, store, _, _, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        // No entries at all -> the initial empty state (two copy variants).
        #expect(management.rows(for: key, filter: .all, query: "").isEmpty)
        #expect(management.summary(for: key).totalCount == 0)
        #expect(AmiVoiceVocabularyManagementCopy.emptyOnTitle
            != AmiVoiceVocabularyManagementCopy.emptyOffTitle)
        #expect(!AmiVoiceVocabularyManagementCopy.emptyOnTitle.isEmpty)
        #expect(!AmiVoiceVocabularyManagementCopy.emptyOffBody.isEmpty)

        var entry = AmiVoiceDictionaryEntry(written: "KoeBridge")
        entry.updateEngineState(for: key) { $0.state = .autoSynced }
        #expect(store.saveEntries([entry]))

        // Entries exist but nothing matches -> the filtered empty state.
        #expect(management.rows(for: key, filter: .all, query: "存在しない語").isEmpty)
        #expect(!AmiVoiceVocabularyManagementCopy.emptyFilteredTitle.isEmpty)
        #expect(!AmiVoiceVocabularyManagementCopy.emptyFilteredBody.isEmpty)
    }

    @Test func quarantineSurfaceShowsRecordedReason() throws {
        let suite = "KoeBridge.AmiVoiceVocabMgmt." + UUID().uuidString
        let (defaults, store, _, _, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let entryID = UUID()
        let occurrences = [Date(timeIntervalSince1970: 1_000), Date(timeIntervalSince1970: 2_000)]

        var entry = AmiVoiceDictionaryEntry(id: entryID, written: "霧峰システム")
        entry.updateEngineState(for: key) { $0.state = .autoDisabled }
        #expect(store.saveEntries([entry]))
        #expect(store.saveMonitoringRecords([AmiVoiceDictionaryMonitoringRecord(
            entryID: entryID,
            profileKey: key,
            lastAutoTransition: AmiVoiceDictionaryMonitoringTransition(
                entryID: entryID,
                kind: .reverseCorrection,
                toState: .autoDisabled,
                at: Date(timeIntervalSince1970: 2_000),
                occurrenceCount: occurrences.count,
                windowDays: 7,
                occurrenceTimestamps: occurrences
            )
        )]))

        let row = try #require(management.rows(for: key, filter: .autoDisabled, query: "").first)
        let info = try #require(management.quarantineInfo(for: row))
        #expect(info.occurrenceCount == 2)
        #expect(info.windowDays == 7)
        #expect(info.occurrenceTimestamps == occurrences)
    }

    @Test func reviewInfoFallsBackToNeutralReasonWithoutLearnedTerm() throws {
        let suite = "KoeBridge.AmiVoiceVocabMgmt." + UUID().uuidString
        let (defaults, _, _, _, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let entry = AmiVoiceDictionaryEntry(written: "霧峰システム", spoken: "きりみねしすてむ")

        let info = management.reviewInfo(for: entry, for: key, learnedTerms: [])
        #expect(info.reason == nil)
        #expect(info.reasonText == AmiVoiceVocabularyManagementCopy.reviewReasonFallback)
        #expect(info.suggestedReading == "きりみねしすてむ")
    }

    @Test func formValidationBlocksAndWarnsPerCopyCategories() throws {
        let suite = "KoeBridge.AmiVoiceVocabMgmt." + UUID().uuidString
        let (defaults, _, _, _, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let empty = management.validateForm(
            written: "  ", spoken: "", family: .hybrid, excluding: nil
        )
        #expect(empty.contains(.emptyWritten))
        #expect(empty.contains(.missingSpoken))
        #expect(empty.filter(\.isBlocking).count >= 2)

        let forbidden = management.validateForm(
            written: "Bad|Word", spoken: "きりみね", family: .hybrid, excluding: nil
        )
        #expect(forbidden.contains(.forbiddenWrittenCharacter))

        let short = management.validateForm(
            written: "霧峰", spoken: "きり", family: .hybrid, excluding: nil
        )
        #expect(short.contains(.shortReading(mora: 2)))
        #expect(short.allSatisfy { !$0.isBlocking })

        // E2E carries no reading: an empty reading is not an error there.
        let e2e = management.validateForm(
            written: "KoeBridge", spoken: nil, family: .e2e, excluding: nil
        )
        #expect(e2e.isEmpty)
    }

    @Test func snapshotDiffCountsAddedUpdatedAndRemoved() {
        let older = AmiVoiceDictionarySyncSnapshot(
            createdAt: Date(timeIntervalSince1970: 1_000),
            profileKey: key,
            trigger: .normal,
            status: .reflected,
            entries: [
                AmiVoiceDictionarySnapshotEntry(
                    entryID: UUID(), written: "Keep", createdAt: Date(), updatedAt: Date(),
                    stateAtSend: .autoSynced
                ),
                AmiVoiceDictionarySnapshotEntry(
                    entryID: UUID(), written: "Change", spoken: "あ", createdAt: Date(),
                    updatedAt: Date(), stateAtSend: .autoSynced
                ),
                AmiVoiceDictionarySnapshotEntry(
                    entryID: UUID(), written: "Drop", createdAt: Date(), updatedAt: Date(),
                    stateAtSend: .autoSynced
                ),
            ]
        )
        let changedID = older.entries[1].entryID
        let newer = AmiVoiceDictionarySyncSnapshot(
            createdAt: Date(timeIntervalSince1970: 2_000),
            profileKey: key,
            trigger: .normal,
            status: .reflected,
            entries: [
                older.entries[0],
                AmiVoiceDictionarySnapshotEntry(
                    entryID: changedID, written: "Change", spoken: "い", createdAt: Date(),
                    updatedAt: Date(), stateAtSend: .autoSynced
                ),
                AmiVoiceDictionarySnapshotEntry(
                    entryID: UUID(), written: "New", createdAt: Date(), updatedAt: Date(),
                    stateAtSend: .autoSynced
                ),
            ]
        )
        let counts = AmiVoiceVocabularyManagement.snapshotDiff(newer: newer, older: older)
        #expect(counts.added == 1)
        #expect(counts.updated == 1)
        #expect(counts.removed == 1)
    }

    @Test func unreflectedSnapshotClearsAfterSuccessfulRetry() async throws {
        let suite = "KoeBridge.AmiVoiceVocabMgmt." + UUID().uuidString
        let (defaults, _, transport, engine, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let aID = UUID()
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: aID, written: "霧峰システム", spoken: "きりみねしすてむ"),
            for: key, state: .readyToSync
        ))
        await engine.setAutomaticSyncEnabled(true)
        #expect(await engine.syncNow(for: key).kind == .success)
        let snapshotA = try #require(await management.syncSnapshots(for: key).first)

        // Grow the set so the rollback actually archives something.
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: UUID(), written: "黒羽重工", spoken: "くろはねじゅうこう"),
            for: key, state: .readyToSync
        ))
        #expect(await engine.syncNow(for: key).kind == .success)
        #expect(management.unreflectedSnapshot(for: key) == nil)

        // The rollback's send fails: the newest snapshot is `.failed`, so the
        // pending-reflection warning and retry affordance surface.
        transport.replaceHandler = { _ in throw AmiVoiceDictionaryTransportError.temporary(.network) }
        let rollback = await management.rollback(for: key, toSnapshotID: snapshotA.id)
        #expect(rollback.kind == .appliedReflectionPending)
        #expect(management.unreflectedSnapshot(for: key)?.status == .failed)

        // A successful retry appends a `.reflected` snapshot at index 0. The
        // stale `.failed` record stays in the append-only history, but the
        // warning must clear — only the newest snapshot decides (TS-07).
        transport.replaceHandler = nil
        let retry = await management.retryPendingReflection(for: key)
        #expect(retry.kind == .success)
        #expect(management.unreflectedSnapshot(for: key) == nil)
        #expect(management.snapshotHistory(for: key).contains { $0.status == .failed })
    }

    @Test func reconcilePreservesApprovedAndManuallyEditedProtectedRows() async throws {
        let suite = "KoeBridge.AmiVoiceVocabMgmt." + UUID().uuidString
        let (defaults, store, _, engine, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        // (a) A pending-review entry approved with the user's reading through
        // the management layer (TS-03). The entry id reuses the LearnedTerm id,
        // so the same term re-derives a pipeline outcome on the next pass.
        let reviewTerm = LearnedTerm(term: "霧峰システム", originalFragment: "霧峰システム株式会社")
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: reviewTerm.id, written: "霧峰システム", spoken: nil),
            for: key, state: .pendingReview
        ))
        await engine.setAutomaticSyncEnabled(true)
        #expect(await management.approveReviewEntry(
            id: reviewTerm.id, reading: "きりみねしすてむ", for: key
        ))

        // (b) A manually edited entry whose reading differs from whatever the
        // pipeline generates for the same term. The row is seeded with the
        // LearnedTerm id first so the edit keeps that id (editing an unknown
        // id would mint a fresh UUID).
        let manualTerm = LearnedTerm(term: "黒羽重工", originalFragment: "黒羽")
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: manualTerm.id, written: "黒羽重工", spoken: "くろはねじゅうこう"),
            for: key, state: .readyToSync
        ))
        let manualOutcome = await management.saveManualEntry(
            id: manualTerm.id, written: "黒羽重工", spoken: "にせよみ",
            className: nil, mode: .sync, for: key
        )
        #expect(manualOutcome.saved)
        #expect(manualOutcome.entryID == manualTerm.id)

        // Whatever outcome the pipeline re-derives for these terms, protected
        // rows are never re-emitted, re-read, demoted, or ignored by reconcile.
        let coordinator = VocabularySyncCoordinator()
        let plan = coordinator.ingest(
            terms: [reviewTerm, manualTerm],
            existingEntries: store.loadEntries(),
            for: key
        )
        let protectedIDs: Set<UUID> = [reviewTerm.id, manualTerm.id]
        #expect(plan.readyUpserts.allSatisfy { !protectedIDs.contains($0.id) })
        #expect(plan.pendingUpserts.allSatisfy { !protectedIDs.contains($0.id) })
        #expect(plan.ignoredIDs.allSatisfy { !protectedIDs.contains($0) })
        #expect(plan.archivedIDs.allSatisfy { !protectedIDs.contains($0) })
        await apply(plan, to: engine, for: key)

        let rows = await engine.entries()
        let approved = try #require(rows.first { $0.id == reviewTerm.id })
        #expect(approved.spoken == "きりみねしすてむ")
        #expect(approved.isProtected)
        #expect(approved.engineState(for: key)?.state == .autoSynced)
        let manual = try #require(rows.first { $0.id == manualTerm.id })
        #expect(manual.spoken == "にせよみ")
        #expect(manual.isProtected)
        #expect(manual.engineState(for: key)?.state == .autoSynced)
    }

    @Test func reconcileStillAppliesPipelineOutcomeToUnprotectedRows() async throws {
        let suite = "KoeBridge.AmiVoiceVocabMgmt." + UUID().uuidString
        let (defaults, store, _, engine, _, _) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        // (c) An unprotected row keeps following the pipeline outcome exactly
        // as before: this ready outcome re-emits the row as .readyToSync with
        // the generated reading (くろはね for the kana written form).
        let term = LearnedTerm(term: "クロハネ", originalFragment: "黒羽")
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: term.id, written: "クロハネ", spoken: "まちがい"),
            for: key, state: .pendingReview
        ))
        let coordinator = VocabularySyncCoordinator()
        let plan = coordinator.ingest(
            terms: [term],
            existingEntries: store.loadEntries(),
            for: key
        )
        let upsert = try #require(plan.readyUpserts.first { $0.id == term.id })
        #expect(upsert.spoken == "くろはね")
        await apply(plan, to: engine, for: key)

        let row = try #require(await engine.entries().first { $0.id == term.id })
        #expect(row.spoken == "くろはね")
        #expect(!row.isProtected)
        #expect(row.engineState(for: key)?.state == .readyToSync)
    }

    @Test func consentAndPendingCopyKeepVerificationMarkersVerbatim() {
        // The three [要確認] items must survive verbatim so review stays aware.
        #expect(AmiVoiceVocabularyManagementCopy.consentItemDestinationBody
            .contains("[要確認：OQ-07 サーバー側プロファイルの保持期間・削除時挙動に関する確定文言を1行追記]"))
        #expect(AmiVoiceVocabularyManagementCopy.formReadingNote
            .contains("[要確認：OQ-05 文字種統一]"))
        #expect(AmiVoiceVocabularyManagementCopy.deleteAllBody(syncedCount: 3)
            .contains("[要確認：OQ-04/OQ-07 サーバー側即時削除の反映タイミングを追記]"))
        #expect(AmiVoiceVocabularyManagementCopy.deleteAllBody(syncedCount: 3).contains("現在 3 語"))

        // The consent panel's three items and its markdown formatting.
        #expect(AmiVoiceVocabularyManagementCopy.consentTitle == "学習した語彙の AmiVoice 自動同期を有効にしますか？")
        #expect(AmiVoiceVocabularyManagementCopy.consentItemSentTitle == "送信するもの")
        #expect(AmiVoiceVocabularyManagementCopy.consentItemDestinationTitle.contains("送信先"))
        #expect(AmiVoiceVocabularyManagementCopy.consentItemControlTitle == "やめ方と管理方法")
        #expect(AmiVoiceVocabularyManagementCopy.consentItemSentBody.contains("**「表記」**"))
        #expect(AmiVoiceVocabularyManagementCopy.consentItemDestinationBody.contains("`nolog`"))
        #expect(AmiVoiceVocabularyManagementCopy.consentAgreeButton == "同意して有効にする")
    }
}

extension AmiVoiceVocabularyManagementTests {
    // NOTE (fixture validity): this suite's profile key is the hybrid engine,
    // whose payload validation requires a kana `spoken` reading for every
    // entry. Entries without one are quarantined during snapshot preparation
    // and the sync returns without ever reaching the transport, so the words
    // below are real hybrid-valid pairs (written + kana reading).

    @Test
    func deleteDuringInFlightReservesFollowUp() async throws {
        let suite = "KoeBridge.deleteDuringInFlightReservesFollowUp." + UUID().uuidString
        let (defaults, store, transport, engine, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let insertedA = await engine.upsertEntry(
            .init(written: "青森", spoken: "あおもり"),
            for: key,
            state: .readyToSync
        )
        #expect(insertedA)

        let insertedB = await engine.upsertEntry(
            .init(written: "函館", spoken: "はこだて"),
            for: key,
            state: .readyToSync
        )
        #expect(insertedB)

        let entryBID = try #require(store.loadEntries().first { $0.written == "函館" }?.id)
        let gate = FollowUpFirstReplaceGate()
        let payloadLog = FollowUpPayloadLog()

        transport.replaceHandler = { payloads in
            await payloadLog.append(payloads)
            await gate.blockFirstReplace()
            return payloads
        }

        await engine.setAutomaticSyncEnabled(true)

        let initialSync = Task {
            await engine.syncNow(for: key, trigger: .userAction)
        }

        let started = await waitForFollowUpPOSTCount(1, transport: transport)
        #expect(started)

        let deleteOutcome = await management.deleteEntry(id: entryBID, for: key)
        #expect(deleteOutcome.kind == .alreadyInFlight)

        await gate.release()

        let reachedFollowUp = await waitForFollowUpPOSTCount(2, transport: transport)
        #expect(reachedFollowUp)

        var drained = false
        for _ in 0..<1_000 {
            if await !engine.isSyncInFlight(for: key) {
                drained = true
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(drained)
        if drained {
            _ = await initialSync.value
        }

        let postCalls = followUpPOSTCount(in: transport)
        #expect(postCalls == 2)

        let payloads = await payloadLog.all()
        let followUpPayloads = try #require(payloads.dropFirst().first)
        #expect(followUpPayloads.contains { $0.written == "青森" })
        #expect(!followUpPayloads.contains { $0.written == "函館" })
    }

    @Test
    func twoDeletesDuringOneFlightProduceSingleFollowUp() async throws {
        let suite = "KoeBridge.twoDeletesDuringOneFlightProduceSingleFollowUp." + UUID().uuidString
        let (defaults, store, transport, engine, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let insertedA = await engine.upsertEntry(
            .init(written: "青森", spoken: "あおもり"),
            for: key,
            state: .readyToSync
        )
        #expect(insertedA)

        let insertedB = await engine.upsertEntry(
            .init(written: "函館", spoken: "はこだて"),
            for: key,
            state: .readyToSync
        )
        #expect(insertedB)

        let insertedC = await engine.upsertEntry(
            .init(written: "盛岡", spoken: "もりおか"),
            for: key,
            state: .readyToSync
        )
        #expect(insertedC)

        let entryBID = try #require(store.loadEntries().first { $0.written == "函館" }?.id)
        let entryCID = try #require(store.loadEntries().first { $0.written == "盛岡" }?.id)
        let gate = FollowUpFirstReplaceGate()
        let payloadLog = FollowUpPayloadLog()

        transport.replaceHandler = { payloads in
            await payloadLog.append(payloads)
            await gate.blockFirstReplace()
            return payloads
        }

        await engine.setAutomaticSyncEnabled(true)

        let initialSync = Task {
            await engine.syncNow(for: key, trigger: .userAction)
        }

        let started = await waitForFollowUpPOSTCount(1, transport: transport)
        #expect(started)

        let deleteBOutcome = await management.deleteEntry(id: entryBID, for: key)
        #expect(deleteBOutcome.kind == .alreadyInFlight)

        let deleteCOutcome = await management.deleteEntry(id: entryCID, for: key)
        #expect(deleteCOutcome.kind == .alreadyInFlight)

        await gate.release()

        let reachedFollowUp = await waitForFollowUpPOSTCount(2, transport: transport)
        #expect(reachedFollowUp)

        var drained = false
        for _ in 0..<1_000 {
            if await !engine.isSyncInFlight(for: key) {
                drained = true
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(drained)
        if drained {
            _ = await initialSync.value
        }

        let postCalls = followUpPOSTCount(in: transport)
        #expect(postCalls == 2)

        let payloads = await payloadLog.all()
        let followUpPayloads = try #require(payloads.dropFirst().first)
        #expect(followUpPayloads.count == 1)
        #expect(followUpPayloads.contains { $0.written == "青森" })
        #expect(!followUpPayloads.contains { $0.written == "函館" })
        #expect(!followUpPayloads.contains { $0.written == "盛岡" })
    }

    @Test
    func deleteWithoutFlightDoesNotReserve() async throws {
        let suite = "KoeBridge.deleteWithoutFlightDoesNotReserve." + UUID().uuidString
        let (defaults, store, transport, engine, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let insertedA = await engine.upsertEntry(
            .init(written: "青森", spoken: "あおもり"),
            for: key,
            state: .readyToSync
        )
        #expect(insertedA)

        let insertedB = await engine.upsertEntry(
            .init(written: "函館", spoken: "はこだて"),
            for: key,
            state: .readyToSync
        )
        #expect(insertedB)

        let entryBID = try #require(store.loadEntries().first { $0.written == "函館" }?.id)
        let payloadLog = FollowUpPayloadLog()

        transport.replaceHandler = { payloads in
            await payloadLog.append(payloads)
            return payloads
        }

        await engine.setAutomaticSyncEnabled(true)

        let deleteOutcome = await management.deleteEntry(id: entryBID, for: key)
        #expect(deleteOutcome.kind != .alreadyInFlight)

        let postCallsAfterDelete = followUpPOSTCount(in: transport)
        #expect(postCallsAfterDelete == 1)

        let payloadsAfterDelete = await payloadLog.all()
        let deletePayloads = try #require(payloadsAfterDelete.last)
        #expect(deletePayloads.contains { $0.written == "青森" })
        #expect(!deletePayloads.contains { $0.written == "函館" })

        _ = await engine.syncNow(for: key, trigger: .userAction)

        let postCallsAfterManualSync = followUpPOSTCount(in: transport)
        #expect(postCallsAfterManualSync == 2)
    }

    @Test
    func followUpFailureDoesNotLoop() async throws {
        let suite = "KoeBridge.followUpFailureDoesNotLoop." + UUID().uuidString
        let (defaults, store, transport, engine, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let insertedA = await engine.upsertEntry(
            .init(written: "青森", spoken: "あおもり"),
            for: key,
            state: .readyToSync
        )
        #expect(insertedA)

        let insertedB = await engine.upsertEntry(
            .init(written: "函館", spoken: "はこだて"),
            for: key,
            state: .readyToSync
        )
        #expect(insertedB)

        let entryBID = try #require(store.loadEntries().first { $0.written == "函館" }?.id)
        let gate = FollowUpFirstReplaceGate()
        let payloadLog = FollowUpPayloadLog()

        // The first send fails with an unclassified error: the overwrite may
        // or may not have landed, so the engine leaves its reflection receipt
        // behind and fences any immediate re-send (the PR #189 design). Later
        // sends succeed.
        transport.replaceHandler = { payloads in
            await payloadLog.append(payloads)
            await gate.blockFirstReplace()
            if await payloadLog.all().count == 1 {
                throw FollowUpReplaceFailure.failed
            }
            return payloads
        }

        await engine.setAutomaticSyncEnabled(true)

        let initialSync = Task {
            await engine.syncNow(for: key, trigger: .userAction)
        }

        let started = await waitForFollowUpPOSTCount(1, transport: transport)
        #expect(started)

        let deleteOutcome = await management.deleteEntry(id: entryBID, for: key)
        #expect(deleteOutcome.kind == .alreadyInFlight)

        await gate.release()

        var drained = false
        for _ in 0..<1_000 {
            if await !engine.isSyncInFlight(for: key) {
                drained = true
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(drained)
        if drained {
            let initialOutcome = await initialSync.value
            #expect(initialOutcome.kind == .storeFailure)
        }

        // The reserved follow-up was attempted but fenced by the leftover
        // reflection receipt: exactly one POST so far, no blind re-send and
        // no retry loop.
        #expect(followUpPOSTCount(in: transport) == 1)
        #expect(store.pendingReflection(key) != nil)

        // The designed recovery path resolves the interrupted reflection and
        // delivers the pending state — the deleted word is gone from the set.
        AmiVoiceDictionarySyncConsentStore(defaults: defaults)
            .record(copyIdentifier: AmiVoiceVocabularyManagementCopy.consentCopyIdentifier, at: Date())
        let resumed = await engine.resumeInterruptedSync(for: key)
        #expect(resumed.kind == .success)
        #expect(followUpPOSTCount(in: transport) == 2)
        #expect(store.pendingReflection(key) == nil)

        let payloads = await payloadLog.all()
        let recoveryPayloads = try #require(payloads.dropFirst().first)
        #expect(recoveryPayloads.contains { $0.written == "青森" })
        #expect(!recoveryPayloads.contains { $0.written == "函館" })

        // The fenced follow-up attempt consumed the reservation: a later
        // ordinary sync sends exactly once, with no extra follow-up behind
        // it. (Had the reservation lingered, this sync's completion would
        // have fired one more send.)
        _ = await engine.syncNow(for: key, trigger: .userAction)
        #expect(followUpPOSTCount(in: transport) == 3)

        for _ in 0..<10 {
            await Task.yield()
        }
        #expect(followUpPOSTCount(in: transport) == 3)
    }
    @Test
    func followUpAfterTemporaryFailureFiresOnceAndIsConsumed() async throws {
        let suite = "KoeBridge.followUpAfterTemporaryFailureFiresOnceAndIsConsumed." + UUID().uuidString
        let (defaults, store, transport, engine, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let insertedA = await engine.upsertEntry(
            .init(written: "青森", spoken: "あおもり"),
            for: key,
            state: .readyToSync
        )
        #expect(insertedA)

        let insertedB = await engine.upsertEntry(
            .init(written: "函館", spoken: "はこだて"),
            for: key,
            state: .readyToSync
        )
        #expect(insertedB)

        let entryBID = try #require(store.loadEntries().first { $0.written == "函館" }?.id)
        let gate = FollowUpFirstReplaceGate()
        let payloadLog = FollowUpPayloadLog()

        // The first two sends fail with a known temporary (network) error —
        // that path resolves the reflection receipt, so the reserved
        // follow-up is not fenced and fires. Later sends succeed. (Retry
        // backoff starts at 30 s, far beyond this test's lifetime.)
        transport.replaceHandler = { payloads in
            await payloadLog.append(payloads)
            await gate.blockFirstReplace()
            if await payloadLog.all().count <= 2 {
                throw AmiVoiceDictionaryTransportError.temporary(.network)
            }
            return payloads
        }

        await engine.setAutomaticSyncEnabled(true)

        let initialSync = Task {
            await engine.syncNow(for: key, trigger: .userAction)
        }

        let started = await waitForFollowUpPOSTCount(1, transport: transport)
        #expect(started)

        let deleteOutcome = await management.deleteEntry(id: entryBID, for: key)
        #expect(deleteOutcome.kind == .alreadyInFlight)

        await gate.release()

        let reachedFollowUp = await waitForFollowUpPOSTCount(2, transport: transport)
        #expect(reachedFollowUp)

        var drained = false
        for _ in 0..<1_000 {
            if await !engine.isSyncInFlight(for: key) {
                drained = true
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(drained)
        if drained {
            let initialOutcome = await initialSync.value
            #expect(initialOutcome.kind == .temporaryFailure)
        }
        #expect(followUpPOSTCount(in: transport) == 2)

        // The follow-up consumed the reservation: this ordinary sync sends
        // exactly once and no further follow-up trails it.
        _ = await engine.syncNow(for: key, trigger: .userAction)
        #expect(followUpPOSTCount(in: transport) == 3)

        for _ in 0..<10 {
            await Task.yield()
        }
        #expect(followUpPOSTCount(in: transport) == 3)
    }

    @Test
    func deleteDuringLaunchPassReservesFollowUp() async throws {
        let suite = "KoeBridge.deleteDuringLaunchPassReservesFollowUp." + UUID().uuidString
        let (defaults, store, transport, engine, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let insertedA = await engine.upsertEntry(
            .init(written: "青森", spoken: "あおもり"),
            for: key,
            state: .readyToSync
        )
        #expect(insertedA)

        let insertedB = await engine.upsertEntry(
            .init(written: "函館", spoken: "はこだて"),
            for: key,
            state: .readyToSync
        )
        #expect(insertedB)

        let entryBID = try #require(store.loadEntries().first { $0.written == "函館" }?.id)
        let gate = FollowUpFirstReplaceGate()
        let payloadLog = FollowUpPayloadLog()

        transport.replaceHandler = { payloads in
            await payloadLog.append(payloads)
            await gate.blockFirstReplace()
            return payloads
        }

        await engine.setAutomaticSyncEnabled(true)

        // The launch pass fetches the (empty) server set, sees the local set
        // diverge, and uploads it — that upload is the in-flight send.
        let launchPass = Task {
            await engine.performLaunchConsistencyPass(for: key)
        }

        let started = await waitForFollowUpPOSTCount(1, transport: transport)
        #expect(started)

        let deleteOutcome = await management.deleteEntry(id: entryBID, for: key)
        #expect(deleteOutcome.kind == .alreadyInFlight)

        await gate.release()

        let reachedFollowUp = await waitForFollowUpPOSTCount(2, transport: transport)
        #expect(reachedFollowUp)

        var drained = false
        for _ in 0..<1_000 {
            if await !engine.isSyncInFlight(for: key) {
                drained = true
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(drained)
        if drained {
            let launchOutcome = await launchPass.value
            #expect(launchOutcome.kind == .success)
        }

        #expect(followUpPOSTCount(in: transport) == 2)

        let payloads = await payloadLog.all()
        let followUpPayloads = try #require(payloads.dropFirst().first)
        #expect(followUpPayloads.contains { $0.written == "青森" })
        #expect(!followUpPayloads.contains { $0.written == "函館" })
    }

    @Test
    func deleteDuringResumeFencesFollowUpAndNextResumeDelivers() async throws {
        let suite = "KoeBridge.deleteDuringResumeFencesFollowUpAndNextResumeDelivers." + UUID().uuidString
        let (defaults, store, transport, engine, _, management) = try makeManagement(suite: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let insertedA = await engine.upsertEntry(
            .init(written: "青森", spoken: "あおもり"),
            for: key,
            state: .readyToSync
        )
        #expect(insertedA)

        let insertedB = await engine.upsertEntry(
            .init(written: "函館", spoken: "はこだて"),
            for: key,
            state: .readyToSync
        )
        #expect(insertedB)

        let entryBID = try #require(store.loadEntries().first { $0.written == "函館" }?.id)
        let gate = FollowUpFirstReplaceGate()
        let payloadLog = FollowUpPayloadLog()

        await engine.setAutomaticSyncEnabled(true)

        // Run one ordinary sync first so the profile exists (the resume path
        // requires a stored profile) and both entries are on the server set.
        let initialOutcome = await engine.syncNow(for: key, trigger: .userAction)
        #expect(initialOutcome.kind == .success)
        #expect(followUpPOSTCount(in: transport) == 1)

        // Seed an interrupted reflection, the state resumeInterruptedSync
        // recovers (same pattern as the monitoring suite).
        let token = try #require(store.beginReflection(key, replacing: nil))
        store.releaseReflection(key, ownedBy: token)
        AmiVoiceDictionarySyncConsentStore(defaults: defaults)
            .record(copyIdentifier: AmiVoiceVocabularyManagementCopy.consentCopyIdentifier, at: Date())

        transport.replaceHandler = { payloads in
            await payloadLog.append(payloads)
            await gate.blockFirstReplace()
            return payloads
        }

        let resume = Task {
            await engine.resumeInterruptedSync(for: key)
        }

        let started = await waitForFollowUpPOSTCount(2, transport: transport)
        #expect(started)

        let deleteOutcome = await management.deleteEntry(id: entryBID, for: key)
        #expect(deleteOutcome.kind == .alreadyInFlight)

        await gate.release()

        var drained = false
        for _ in 0..<1_000 {
            if await !engine.isSyncInFlight(for: key) {
                drained = true
                break
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(drained)
        if drained {
            // The recovery send's post-send fence compares the store with
            // the rows captured before the send; the mid-flight delete
            // changed them, so this resume ends as a store failure and the
            // reflection receipt stays (the PR #189 design). The reserved
            // follow-up was attempted by the wrapper and fenced the same
            // way — no extra send happened.
            let resumeOutcome = await resume.value
            #expect(resumeOutcome.kind == .storeFailure)
        }
        #expect(followUpPOSTCount(in: transport) == 2)
        #expect(store.pendingReflection(key) != nil)

        // The next resume delivers the pending state: the deleted word is
        // gone from the set, the receipt clears, and — because the first
        // resume's wrapper already consumed the reservation — no extra
        // follow-up trails this send.
        let secondResume = await engine.resumeInterruptedSync(for: key)
        #expect(secondResume.kind == .success)
        #expect(followUpPOSTCount(in: transport) == 3)
        #expect(store.pendingReflection(key) == nil)

        let payloads = await payloadLog.all()
        let deliveredPayloads = try #require(payloads.last)
        #expect(deliveredPayloads.contains { $0.written == "青森" })
        #expect(!deliveredPayloads.contains { $0.written == "函館" })

        for _ in 0..<10 {
            await Task.yield()
        }
        #expect(followUpPOSTCount(in: transport) == 3)
    }
}

private actor FollowUpFirstReplaceGate {
    private var firstReplaceStarted = false
    private var released = false
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func blockFirstReplace() async {
        guard !firstReplaceStarted else {
            return
        }

        firstReplaceStarted = true

        guard !released else {
            return
        }

        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func release() {
        guard !released else {
            return
        }

        released = true
        let waiters = releaseWaiters
        releaseWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }
}

private actor FollowUpPayloadLog {
    private var values: [[AmiVoiceDictionaryWordPayload]] = []

    func append(_ payloads: [AmiVoiceDictionaryWordPayload]) {
        values.append(payloads)
    }

    func all() -> [[AmiVoiceDictionaryWordPayload]] {
        values
    }
}

private enum FollowUpReplaceFailure: Error {
    case failed
}

private func followUpPOSTCount(in transport: MockAmiVoiceDictionaryTransport) -> Int {
    transport.calls.filter { $0.method == "POST" }.count
}

private func waitForFollowUpPOSTCount(
    _ expectedCount: Int,
    transport: MockAmiVoiceDictionaryTransport
) async -> Bool {
    for _ in 0..<5_000 {
        if followUpPOSTCount(in: transport) >= expectedCount {
            return true
        }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return followUpPOSTCount(in: transport) >= expectedCount
}
