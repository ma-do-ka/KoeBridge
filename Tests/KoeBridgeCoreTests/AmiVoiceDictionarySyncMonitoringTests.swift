import Foundation
import Testing
@testable import KoeBridgeCore

private final class MonitoringTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) { current = start }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func set(_ date: Date) {
        lock.lock()
        current = date
        lock.unlock()
    }

    func advance(by interval: TimeInterval) {
        lock.lock()
        current += interval
        lock.unlock()
    }
}

private final class MonitoringAsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isOpen {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }

    func open() {
        lock.lock()
        isOpen = true
        let pending = waiters
        waiters = []
        lock.unlock()
        for waiter in pending { waiter.resume() }
    }
}

private struct MonitoringFixture {
    let suiteName: String
    let defaults: UserDefaults
    let store: AmiVoiceDictionarySyncStore
    let transport: MockAmiVoiceDictionaryTransport
    let clock: MonitoringTestClock
    let engine: AmiVoiceDictionarySyncEngine
    let monitor: AmiVoiceDictionarySyncMonitor
    let key: AmiVoiceDictionaryProfileKey

    func cleanup() {
        defaults.removePersistentDomain(forName: suiteName)
    }
}

private func makeMonitoringFixture(
    engine: AmiVoiceEngine = .e2eJapaneseGeneral,
    start: Date = Date(timeIntervalSince1970: 1_700_000_000)
) throws -> MonitoringFixture {
    let suite = "KoeBridge.AmiVoiceSyncMonitoring." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let store = AmiVoiceDictionarySyncStore(defaults: defaults)
    let transport = MockAmiVoiceDictionaryTransport()
    let clock = MonitoringTestClock(start)
    let syncEngine = AmiVoiceDictionarySyncEngine(
        store: store,
        transport: transport,
        apiKeyProvider: { "fixture-key" },
        now: { clock.now }
    )
    let monitor = AmiVoiceDictionarySyncMonitor(
        store: store,
        engine: syncEngine,
        now: { clock.now }
    )
    return MonitoringFixture(
        suiteName: suite,
        defaults: defaults,
        store: store,
        transport: transport,
        clock: clock,
        engine: syncEngine,
        monitor: monitor,
        key: AmiVoiceDictionaryProfileKey(engine: engine, samplingRate: .rate16k)
    )
}

struct AmiVoiceDictionarySyncMonitoringTests {
    @Test func interruptedOverwriteHoldsEveryImplicitTriggerWithoutTransport() async throws {
        let f = try makeMonitoringFixture()
        defer { f.cleanup() }
        f.store.automaticSyncEnabled = true
        let held = try #require(f.store.beginReflection(f.key, replacing: nil))
        let reopened = AmiVoiceDictionarySyncStore(defaults: f.defaults)
        let engine = AmiVoiceDictionarySyncEngine(
            store: reopened, transport: f.transport, apiKeyProvider: { "fixture" })
        #expect(reopened.showsInterruptedReflection(f.key))
        #expect(await engine.performLaunchConsistencyPass(for: f.key).kind == .storeFailure)
        for trigger in [AmiVoiceDictionarySyncTrigger.debounced, .retry, .launch, .userAction, .rollback, .deleteAll] {
            #expect(await engine.syncNow(for: f.key, trigger: trigger).kind == .storeFailure)
        }
        #expect(await engine.resumeInterruptedSync(for: f.key).kind == .disabled)
        #expect(f.transport.calls.isEmpty)
        #expect(reopened.pendingReflection(f.key) == held)
    }

    private func prepareRejection(_ f: MonitoringFixture) async throws {
        for word in ["BadWord", "KoeBridge"] {
            let added = await f.engine.upsertEntry(
                AmiVoiceDictionaryEntry(written: word, createdAt: t0), for: f.key, state: .readyToSync)
            try #require(added)
        }
        await f.engine.setAutomaticSyncEnabled(true)
    }

    @Test func entryRejectionStopsAfterOptOutOrTaskCancellation() async throws {
        for optOut in [true, false] {
            let f = try makeMonitoringFixture()
            defer { f.cleanup() }
            try await prepareRejection(f)
            let store = f.store
            let engine = f.engine
            let key = f.key
            f.transport.replaceHandler = { _ in
                if optOut {
                    store.automaticSyncEnabled = false
                } else {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                throw AmiVoiceDictionaryTransportError.entryValidation(.init(field: .written, value: "BadWord"))
            }
            let request = Task { await engine.syncNow(for: key) }
            let outcome = await request.value
            #expect(outcome.kind == (optOut ? .disabled : .temporaryFailure))
            #expect(request.isCancelled == !optOut)
            #expect(store.pendingReflection(key) == nil)
            #expect(f.transport.calls.map(\.method) == ["POST"])
            let status = await engine.status(for: key)
            #expect(status.quarantinedCount == 1)
            #expect(status.pendingCount == 1)
            if !optOut { #expect(status.manualIssue == .cancelled) }
        }
    }

    @Test func recoveryRejectionConsumesTicketAndNextSyncSendsOnlySurvivor() async throws {
        let f = try makeMonitoringFixture()
        defer { f.cleanup() }
        try await prepareRejection(f)
        let store = f.store
        let key = f.key
        AmiVoiceDictionarySyncConsentStore(defaults: f.defaults)
            .record(copyIdentifier: AmiVoiceVocabularyManagementCopy.consentCopyIdentifier, at: t0)
        // Interrupt a real attempt after the engine creates its profile and ticket.
        f.transport.replaceHandler = { _ in throw CancellationError() }
        #expect(await f.engine.syncNow(for: key).kind == .storeFailure)
        let prior = try #require(store.pendingReflection(key))
        f.transport.resetCalls()
        f.transport.replaceHandler = { _ in
            let ticket = try #require(store.pendingReflection(key))
            #expect(ticket != prior)
            throw AmiVoiceDictionaryTransportError.entryValidation(.init(field: .written, value: "BadWord"))
        }
        let rejected = await f.engine.resumeInterruptedSync(for: key)
        #expect(rejected.kind == .validationFailed)
        #expect(rejected.quarantinedCount == 1)
        #expect(store.pendingReflection(key) == nil)
        #expect(await f.engine.resumeInterruptedSync(for: key).kind == .storeFailure)
        #expect(f.transport.calls.map(\.method) == ["POST"])
        f.transport.replaceHandler = nil
        #expect(await f.engine.syncNow(for: key).kind == .success)
        #expect(f.transport.calls.map(\.method) == ["POST", "POST"])
        #expect(f.transport.calls.last?.payloads.map(\.written) == ["KoeBridge"])
        #expect(store.pendingReflection(key) == nil)
    }

    @Test func rejectionDoesNotQuarantineANewerOrRemovedRevision() async throws {
        enum Change: CaseIterable, Sendable { case edit, archive, removed, reusedGeneration }
        for change in Change.allCases {
            let f = try makeMonitoringFixture()
            defer { f.cleanup() }
            try await prepareRejection(f)
            let store = f.store
            let key = f.key
            let target = try #require(store.loadEntries().first { $0.written == "BadWord" })
            f.transport.replaceHandler = { _ in
                var rows = store.loadEntries()
                let index = try #require(rows.firstIndex { $0.id == target.id })
                switch change {
                case .edit:
                    rows[index].written = "Edited"
                    rows[index].updateEngineState(for: key) { $0.generation &+= 1 }
                case .archive:
                    rows[index].updateEngineState(for: key) {
                        $0.state = .archived
                        $0.generation &+= 1
                    }
                case .removed:
                    rows.remove(at: index)
                case .reusedGeneration:
                    rows[index].written = "Replacement"
                }
                try #require(store.saveEntries(rows))
                throw AmiVoiceDictionaryTransportError.entryValidation(.init(field: .written, value: "BadWord"))
            }
            let outcome = await f.engine.syncNow(for: key)
            #expect(outcome.kind == .validationFailed)
            #expect(outcome.quarantinedCount == 0)
            #expect(store.pendingReflection(key) == nil)
            #expect(f.transport.calls.map(\.method) == ["POST"])
            let remaining = store.loadEntries().first { $0.id == target.id }
            switch change {
            case .removed: #expect(remaining == nil)
            case .archive: #expect(remaining?.engineState(for: key)?.state == .archived)
            case .edit, .reusedGeneration:
                #expect(remaining?.engineState(for: key)?.state == .readyToSync)
                #expect(remaining?.engineState(for: key)?.dirty == true)
            }
        }
    }

    @Test func lateEntryRejectionRequiresBothActiveAndPersistedTicket() async throws {
        for replacePersisted in [false, true] {
            let f = try makeMonitoringFixture()
            defer { f.cleanup() }
            try await prepareRejection(f)
            let store = f.store
            let key = f.key
            let other = AmiVoiceDictionarySyncStore(defaults: f.defaults)
            f.transport.replaceHandler = { _ in
                let ticket = try #require(store.pendingReflection(key))
                if replacePersisted {
                    // The original store still owns its in-memory ticket.
                    let next = try #require(other.beginReflection(key, replacing: ticket))
                    #expect(next != ticket)
                } else {
                    // The receipt still matches, but the active owner is gone.
                    store.releaseReflection(key, ownedBy: ticket)
                }
                throw AmiVoiceDictionaryTransportError.entryValidation(.init(field: .written, value: "BadWord"))
            }
            #expect(await f.engine.syncNow(for: key).kind == .storeFailure)
            let held = try #require(store.pendingReflection(key))
            #expect(other.ownsReflection(key, token: held) == replacePersisted)
            #expect(await f.engine.status(for: key).quarantinedCount == 0)
            #expect(await f.engine.syncNow(for: key).kind == .storeFailure)
            #expect(store.pendingReflection(key) == held)
            #expect(f.transport.calls.map(\.method) == ["POST"])
        }
    }

    @Test func unclassifiedPostBlocksAutomaticTriggersAcrossReopenUntilManualSync() async throws {
        let f = try makeMonitoringFixture()
        defer { f.cleanup() }
        try await prepareRejection(f)
        f.transport.replaceHandler = { _ in throw AmiVoiceDictionaryTransportError.unclassified }
        #expect(await f.engine.syncNow(for: f.key).kind == .temporaryFailure)
        #expect(f.store.pendingReflection(f.key) == nil)
        f.transport.replaceHandler = nil
        let reopened = AmiVoiceDictionarySyncStore(defaults: f.defaults)
        let engine = AmiVoiceDictionarySyncEngine(
            store: reopened, transport: f.transport, apiKeyProvider: { "fixture" })
        #expect(await engine.performLaunchConsistencyPass(for: f.key).kind == .temporaryFailure)
        for trigger in [AmiVoiceDictionarySyncTrigger.debounced, .retry, .launch] {
            #expect(await engine.syncNow(for: f.key, trigger: trigger).kind == .temporaryFailure)
        }
        #expect(await engine.resyncAfterMonitoredQuarantine(for: f.key).kind == .temporaryFailure)
        #expect(await engine.status(for: f.key).manualIssue == .unclassified)
        #expect(f.transport.calls.map(\.method) == ["POST"])
        #expect(await engine.resumeManuallyHeldSync(for: f.key).kind == .success)
        #expect(await engine.status(for: f.key).manualIssue == nil)
        #expect(f.transport.calls.map(\.method) == ["POST", "POST"])
    }

    @Test func everyManualIssueBlocksAutomaticTransport() async throws {
        let failures: [AmiVoiceDictionaryTransportError?] = [
            .malformedResponse, .temporary(.unexpectedStatus(302)), .temporary(.cancelled), nil
        ]
        for failure in failures {
            let f = try makeMonitoringFixture()
            defer { f.cleanup() }
            try await prepareRejection(f)
            if let failure {
                f.transport.replaceHandler = { _ in throw failure }
                #expect(await f.engine.syncNow(for: f.key).kind == .temporaryFailure)
                #expect(!Task.isCancelled)
            } else {
                #expect(await f.engine.syncNow(for: f.key).kind == .success)
                var profiles = f.store.loadProfiles()
                let index = try #require(profiles.indices.first)
                profiles[index].manualIssueCode = "later-code"
                profiles[index].lastResult = .temporaryFailure
                profiles[index].lastErrorClass = .unknown
                _ = f.store.saveProfiles(profiles)
            }
            #expect(f.store.profile(for: f.key)?.manualIssueCode != nil)
            f.transport.replaceHandler = nil
            let callCount = f.transport.calls.count
            #expect(await f.engine.performLaunchConsistencyPass(for: f.key).kind == .temporaryFailure)
            for trigger in [AmiVoiceDictionarySyncTrigger.debounced, .retry, .launch] {
                #expect(await f.engine.syncNow(for: f.key, trigger: trigger).kind == .temporaryFailure)
            }
            #expect(await f.engine.resyncAfterMonitoredQuarantine(for: f.key).kind == .temporaryFailure)
            #expect(f.transport.calls.count == callCount)
        }
    }

    @Test func deleteAllAndRollbackCanCrossManualHold() async throws {
        let deletion = try makeMonitoringFixture()
        defer { deletion.cleanup() }
        try await prepareRejection(deletion)
        deletion.transport.replaceHandler = { _ in throw AmiVoiceDictionaryTransportError.unclassified }
        #expect(await deletion.engine.syncNow(for: deletion.key).kind == .temporaryFailure)
        #expect(deletion.store.profile(for: deletion.key)?.manualIssueCode != nil)
        deletion.transport.replaceHandler = nil
        let deleteCallCount = deletion.transport.calls.count
        #expect(await deletion.engine.deleteAllServerWords(for: deletion.key).kind == .success)
        #expect(deletion.transport.calls.count > deleteCallCount)
        #expect(deletion.transport.calls.last?.method == "POST")

        let rollback = try makeMonitoringFixture()
        defer { rollback.cleanup() }
        try await prepareRejection(rollback)
        #expect(await rollback.engine.syncNow(for: rollback.key).kind == .success)
        let snapshot = try #require(rollback.store.snapshots(for: rollback.key).first)
        rollback.transport.replaceHandler = { _ in throw AmiVoiceDictionaryTransportError.unclassified }
        #expect(await rollback.engine.syncNow(for: rollback.key).kind == .temporaryFailure)
        #expect(rollback.store.profile(for: rollback.key)?.manualIssueCode != nil)
        rollback.transport.replaceHandler = nil
        let rollbackCallCount = rollback.transport.calls.count
        _ = await rollback.engine.rollbackProfile(for: rollback.key, toSnapshotID: snapshot.id)
        #expect(rollback.transport.calls.count > rollbackCallCount)
        #expect(rollback.transport.calls.last?.method == "POST")
    }

    @Test func onlyExplicitSyncNowResumesManualHold() async throws {
        let f = try makeMonitoringFixture()
        defer { f.cleanup() }
        try await prepareRejection(f)
        f.transport.replaceHandler = { _ in throw AmiVoiceDictionaryTransportError.unclassified }
        #expect(await f.engine.syncNow(for: f.key).kind == .temporaryFailure)
        #expect(f.store.profile(for: f.key)?.manualIssueCode != nil)
        f.transport.replaceHandler = nil
        let callCount = f.transport.calls.count
        #expect(await f.engine.syncNow(for: f.key).kind == .temporaryFailure)
        #expect(f.transport.calls.count == callCount)
        #expect(await f.engine.resumeManuallyHeldSync(for: f.key).kind == .success)
        #expect(f.transport.calls.count > callCount)
        #expect(f.store.profile(for: f.key)?.manualIssueCode == nil)
    }

    @Test func receiptOwnershipAndManualRecoveryAreSingleUse() async throws {
        let f = try makeMonitoringFixture()
        defer { f.cleanup() }
        let _ = try await syncedEntry(f, written: "Fixture", createdAt: t0)
        let consent = AmiVoiceDictionarySyncConsentStore(defaults: f.defaults)
        consent.record(copyIdentifier: AmiVoiceVocabularyManagementCopy.consentCopyIdentifier, at: t0)
        let first = try #require(f.store.beginReflection(f.key, replacing: nil))
        f.store.releaseReflection(f.key, ownedBy: first)
        let second = try #require(f.store.beginReflection(f.key, replacing: first))
        #expect(!f.store.resolveReflection(f.key, ownedBy: first))
        f.store.releaseReflection(f.key, ownedBy: second)
        f.transport.resetCalls()
        f.transport.replaceHandler = { _ in throw AmiVoiceDictionaryTransportError.temporary(.network) }
        #expect(await f.engine.resumeInterruptedSync(for: f.key).kind == .storeFailure)
        #expect(await f.engine.syncNow(for: f.key, trigger: .retry).kind == .storeFailure)
        #expect(f.store.showsInterruptedReflection(f.key))
        #expect(f.transport.calls.map(\.method) == ["POST"])
        f.transport.replaceHandler = nil
        #expect(await f.engine.resumeInterruptedSync(for: f.key).kind == .success)
        #expect(f.store.pendingReflection(f.key) == nil)
        #expect(await f.engine.resumeInterruptedSync(for: f.key).kind == .storeFailure)
        #expect(f.transport.calls.map(\.method) == ["POST", "POST"])
    }

    @Test func interruptionDuringKeyLookupPreventsStaleOrUnconsentedRecovery() async throws {
        for mode in 0...3 {
            let f = try makeMonitoringFixture()
            defer { f.cleanup() }
            let _ = try await syncedEntry(f, written: "Fixture", createdAt: t0)
            let consent = AmiVoiceDictionarySyncConsentStore(defaults: f.defaults)
            consent.record(copyIdentifier: AmiVoiceVocabularyManagementCopy.consentCopyIdentifier, at: t0)
            let first = try #require(f.store.beginReflection(f.key, replacing: nil))
            f.store.releaseReflection(f.key, ownedBy: first)
            f.transport.resetCalls()
            let gate = MonitoringAsyncGate()
            let entered = LockedFlag()
            let engine = AmiVoiceDictionarySyncEngine(store: f.store, transport: f.transport, apiKeyProvider: {
                entered.set()
                await gate.wait()
                return "fixture"
            })
            let key = f.key
            let request = Task { await engine.resumeInterruptedSync(for: key) }
            for _ in 0..<1000 where !entered.isSet { try await Task.sleep(for: .milliseconds(1)) }
            #expect(entered.isSet)
            switch mode {
            case 0: f.store.automaticSyncEnabled = false
            case 1: request.cancel()
            case 2: consent.clear()
            default: #expect(f.store.saveEntries([]))
            }
            gate.open()
            let result = await request.value
            #expect(result.kind == .disabled || result.kind == .storeFailure)
            #expect(f.transport.calls.isEmpty)
            #expect(f.store.pendingReflection(key) == first)
        }
    }

    @Test func acceptedSendWithLostLocalOwnershipRemainsUnverified() async throws {
        let f = try makeMonitoringFixture()
        defer { f.cleanup() }
        let _ = try await syncedEntry(f, written: "Fixture", createdAt: t0)
        f.transport.resetCalls()
        let store = f.store
        f.transport.replaceHandler = { payloads in
            store.automaticSyncEnabled = false
            return payloads
        }
        #expect(await f.engine.syncNow(for: f.key).kind == .storeFailure)
        #expect(f.store.showsInterruptedReflection(f.key))
        f.store.automaticSyncEnabled = true
        #expect(await f.engine.performLaunchConsistencyPass(for: f.key).kind == .storeFailure)
        #expect(f.transport.calls.map(\.method) == ["POST"])
    }

    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    /// Upserts one entry, enables sync, and syncs it so it lands in
    /// `autoSynced` with `lastSyncedAt` = the clock's current time.
    private func syncedEntry(
        _ fixture: MonitoringFixture,
        id: UUID = UUID(),
        written: String,
        createdAt: Date
    ) async throws -> UUID {
        #expect(await fixture.engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: id, written: written, createdAt: createdAt),
            for: fixture.key,
            state: .readyToSync
        ))
        await fixture.engine.setAutomaticSyncEnabled(true)
        let outcome = await fixture.engine.syncNow(for: fixture.key)
        #expect(outcome.kind == .success)
        return id
    }

    @Test func credentialWaitReservesTheProfileAndOptOutPreventsTransmission() async throws {
        for launch in [false, true] {
            let f = try makeMonitoringFixture()
            defer { f.cleanup() }
            f.store.automaticSyncEnabled = true
            let entered = LockedFlag()
            let gate = MonitoringAsyncGate()
            let engine = AmiVoiceDictionarySyncEngine(store: f.store, transport: f.transport, apiKeyProvider: {
                entered.set()
                await gate.wait()
                return "fixture"
            })
            let key = f.key
            let first = Task {
                if launch { return await engine.performLaunchConsistencyPass(for: key) }
                return await engine.syncNow(for: key)
            }
            for _ in 0..<1000 where !entered.isSet { try await Task.sleep(for: .milliseconds(1)) }
            #expect(entered.isSet)
            let reserved = await engine.isSyncInFlight(for: key)
            #expect(reserved)
            if reserved {
                #expect(await engine.performLaunchConsistencyPass(for: key).kind == .alreadyInFlight)
                #expect(await engine.syncNow(for: key).kind == .alreadyInFlight)
            }
            await engine.setAutomaticSyncEnabled(false)
            gate.open()
            #expect(await first.value.kind == .disabled)
            #expect(f.transport.calls.isEmpty)
            #expect(await engine.isSyncInFlight(for: key) == false)
        }
    }

    @Test func resetAndObserveRetryConflictsWithoutErasingAnotherWriter() async throws {
        let f = try makeMonitoringFixture()
        defer { f.cleanup() }
        let otherID = UUID()
        let resetID = UUID()
        let other = AmiVoiceDictionarySyncStore(defaults: f.defaults)
        #expect(other.saveMonitoringRecords([.init(entryID: otherID, profileKey: f.key)]))
        let observedID = UUID()
        #expect(other.saveObservedCorrections([.init(termID: observedID, createdAt: f.clock.now,
            pairFingerprint: "fixture", lastObservedAt: f.clock.now)]))
        await f.monitor.resetCorrectionTracking(entryID: resetID, for: f.key)
        #expect(await f.monitor.monitoringRecord(entryID: resetID, for: f.key)?.lastManualEditAt != nil)
        let term = LearnedTerm(term: "one", originalFragment: "two", sourceRecordID: UUID())
        _ = await f.monitor.observe(learnedTerms: [term], for: f.key)
        _ = await f.monitor.observe(learnedTerms: [term], for: f.key)
        let reloaded = AmiVoiceDictionarySyncStore(defaults: f.defaults)
        #expect(Set(reloaded.loadMonitoringRecords().map(\.entryID)) == Set([resetID, otherID]))
        #expect(Set(reloaded.loadObservedCorrections().map(\.termID)) == Set([term.id, observedID]))
        #expect(f.transport.calls.isEmpty)
    }

    @Test func reCorrectionBelowThresholdKeepsEntrySynced() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        let syncedAt = fixture.clock.now
        let source = LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: t0.addingTimeInterval(-60))
        let c1 = LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: syncedAt.addingTimeInterval(3_600))
        let c2 = LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: syncedAt.addingTimeInterval(7_200))

        var report = await fixture.monitor.observe(learnedTerms: [source, c1], for: fixture.key)
        #expect(report.transitions.isEmpty)
        report = await fixture.monitor.observe(learnedTerms: [source, c1, c2], for: fixture.key)
        #expect(report.transitions.isEmpty)

        let rows = await fixture.engine.entries()
        #expect(rows.first { $0.id == entryID }?.engineState(for: fixture.key)?.state == .autoSynced)
        let record = await fixture.monitor.monitoringRecord(entryID: entryID, for: fixture.key)
        #expect(record?.reCorrectionTimestamps.count == 2)
    }

    @Test func reCorrectionThirdOccurrenceWithinWindowMovesEntryToReview() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        let syncedAt = fixture.clock.now
        let source = LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: t0.addingTimeInterval(-60))
        let corrections = (1...3).map {
            LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: syncedAt.addingTimeInterval(TimeInterval($0) * 3_600))
        }

        let report = await fixture.monitor.observe(learnedTerms: [source] + corrections, for: fixture.key)
        #expect(report.transitions.count == 1)
        #expect(report.transitions.first?.kind == .reCorrection)
        #expect(report.transitions.first?.toState == .pendingReview)
        #expect(report.transitions.first?.occurrenceCount == 3)
        #expect(report.transitions.first?.windowDays == Int(AmiVoiceDictionaryMonitoringPolicy.reCorrectionWindow / 86_400))

        // U-01: review state leaves the syncable set.
        let rows = await fixture.engine.entries()
        let engineState = rows.first { $0.id == entryID }?.engineState(for: fixture.key)
        #expect(engineState?.state == .pendingReview)
        #expect(engineState?.state.participatesInSnapshot == false)
        #expect(engineState?.lastErrorDetail?.contains("re-correction") == true)
        let status = await fixture.engine.status(for: fixture.key)
        #expect(status.pendingReviewCount == 1)

        let record = await fixture.monitor.monitoringRecord(entryID: entryID, for: fixture.key)
        #expect(record?.lastAutoTransition?.occurrenceTimestamps.count == 3)
    }

    @Test func correctionsBeforeEntrySyncNeverCount() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        let syncedAt = fixture.clock.now
        let source = LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: t0.addingTimeInterval(-60))
        // Same pair as the source correction, but created before the sync.
        let preSync = LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: syncedAt.addingTimeInterval(-10))

        let report = await fixture.monitor.observe(learnedTerms: [source, preSync], for: fixture.key)
        #expect(report.transitions.isEmpty)
        let record = await fixture.monitor.monitoringRecord(entryID: entryID, for: fixture.key)
        #expect(record?.reCorrectionTimestamps.isEmpty == true)
        #expect(record?.reverseCorrectionTimestamps.isEmpty == true)
    }

    @Test func occurrencesOutsideWindowDoNotAccumulate() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        let syncedAt = fixture.clock.now
        let source = LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: t0.addingTimeInterval(-60))
        let c1 = LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: syncedAt.addingTimeInterval(100))
        let c2 = LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: syncedAt.addingTimeInterval(200))
        _ = await fixture.monitor.observe(learnedTerms: [source, c1, c2], for: fixture.key)
        #expect(await fixture.monitor.monitoringRecord(entryID: entryID, for: fixture.key)?.reCorrectionTimestamps.count == 2)

        // One day past the re-correction window the first two occurrences
        // fall outside it; the third alone cannot reach the threshold.
        fixture.clock.advance(by: AmiVoiceDictionaryMonitoringPolicy.reCorrectionWindow + 86_400)
        let c3 = LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: fixture.clock.now)
        let report = await fixture.monitor.observe(learnedTerms: [source, c1, c2, c3], for: fixture.key)
        #expect(report.transitions.isEmpty)
        let record = await fixture.monitor.monitoringRecord(entryID: entryID, for: fixture.key)
        #expect(record?.reCorrectionTimestamps.count == 1)
        let rows = await fixture.engine.entries()
        #expect(rows.first { $0.id == entryID }?.engineState(for: fixture.key)?.state == .autoSynced)
    }

    @Test func reverseCorrectionSingleOccurrenceNeverQuarantines() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        let syncedAt = fixture.clock.now
        let r1 = LearnedTerm(term: "Different", originalFragment: "KoeBridge", createdAt: syncedAt.addingTimeInterval(100))

        let report = await fixture.monitor.observe(learnedTerms: [r1], for: fixture.key)
        #expect(report.transitions.isEmpty)
        let rows = await fixture.engine.entries()
        #expect(rows.first { $0.id == entryID }?.engineState(for: fixture.key)?.state == .autoSynced)
        #expect(await fixture.monitor.monitoringRecord(entryID: entryID, for: fixture.key)?.reverseCorrectionTimestamps.count == 1)
    }

    @Test func reverseCorrectionTwoOccurrencesQuarantineAndFireImmediateSync() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        fixture.transport.resetCalls()
        let syncedAt = fixture.clock.now
        let r1 = LearnedTerm(term: "Different", originalFragment: "KoeBridge", createdAt: syncedAt.addingTimeInterval(100))
        let r2 = LearnedTerm(term: "OtherText", originalFragment: "KoeBridge", createdAt: syncedAt.addingTimeInterval(200))

        let report = await fixture.monitor.observe(learnedTerms: [r1, r2], for: fixture.key)
        #expect(report.transitions.count == 1)
        #expect(report.transitions.first?.kind == .reverseCorrection)
        #expect(report.transitions.first?.toState == .autoDisabled)
        #expect(report.transitions.first?.windowDays == Int(AmiVoiceDictionaryMonitoringPolicy.reverseCorrectionWindow / 86_400))

        let rows = await fixture.engine.entries()
        let engineState = rows.first { $0.id == entryID }?.engineState(for: fixture.key)
        #expect(engineState?.state == .autoDisabled)
        #expect(engineState?.lastErrorDetail?.contains("reverse-correction") == true)

        // U-02: the immediate re-sync already ran before observe returned and
        // pushed the quarantined entry out of the server set.
        let posts = fixture.transport.calls.filter { $0.method == "POST" }
        #expect(posts.count == 1)
        #expect(posts.last?.payloads.map(\.written).contains("KoeBridge") == false)
    }

    @Test func manualEditWithinTwentyFourHoursSuppressesQuarantine() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        let syncedAt = fixture.clock.now

        // B-4 reset hook after a manual edit arms the 24-hour guard.
        await fixture.monitor.resetCorrectionTracking(entryID: entryID, for: fixture.key)
        let r1 = LearnedTerm(term: "Different", originalFragment: "KoeBridge", createdAt: syncedAt.addingTimeInterval(100))
        let r2 = LearnedTerm(term: "OtherText", originalFragment: "KoeBridge", createdAt: syncedAt.addingTimeInterval(200))
        var report = await fixture.monitor.observe(learnedTerms: [r1, r2], for: fixture.key)
        #expect(report.transitions.isEmpty)
        var rows = await fixture.engine.entries()
        #expect(rows.first { $0.id == entryID }?.engineState(for: fixture.key)?.state == .autoSynced)

        // Once the guard interval elapses, the same accumulated count fires.
        fixture.clock.advance(by: AmiVoiceDictionaryMonitoringPolicy.manualEditGuardInterval + 3_600)
        let r3 = LearnedTerm(term: "YetAnother", originalFragment: "KoeBridge", createdAt: fixture.clock.now)
        report = await fixture.monitor.observe(learnedTerms: [r1, r2, r3], for: fixture.key)
        #expect(report.transitions.first?.kind == .reverseCorrection)
        rows = await fixture.engine.entries()
        #expect(rows.first { $0.id == entryID }?.engineState(for: fixture.key)?.state == .autoDisabled)
    }

    @Test func contentEditResetsBothCountersAndRearmsGuard() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        let syncedAt = fixture.clock.now
        let source = LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: t0.addingTimeInterval(-60))
        let c1 = LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: syncedAt.addingTimeInterval(100))
        let r1 = LearnedTerm(term: "Different", originalFragment: "KoeBridge", createdAt: syncedAt.addingTimeInterval(150))
        _ = await fixture.monitor.observe(learnedTerms: [source, c1, r1], for: fixture.key)
        var record = await fixture.monitor.monitoringRecord(entryID: entryID, for: fixture.key)
        #expect(record?.reCorrectionTimestamps.count == 1)
        #expect(record?.reverseCorrectionTimestamps.count == 1)

        // A content edit through upsertEntry advances updatedAt; the monitor
        // treats it as a manual edit and zeroes both counters.
        fixture.clock.advance(by: 60)
        #expect(await fixture.engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: entryID, written: "KoeBridgePro", createdAt: t0, updatedAt: fixture.clock.now),
            for: fixture.key,
            state: .readyToSync
        ))
        _ = await fixture.monitor.observe(learnedTerms: [source, c1, r1], for: fixture.key)
        record = await fixture.monitor.monitoringRecord(entryID: entryID, for: fixture.key)
        #expect(record?.reCorrectionTimestamps.isEmpty == true)
        #expect(record?.reverseCorrectionTimestamps.isEmpty == true)
        #expect(record?.lastManualEditAt == fixture.clock.now)
    }

    @Test func reApprovalIntoSyncedSetResetsCounters() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        let syncedAt = fixture.clock.now
        let r1 = LearnedTerm(term: "Different", originalFragment: "KoeBridge", createdAt: syncedAt.addingTimeInterval(100))
        let r2 = LearnedTerm(term: "OtherText", originalFragment: "KoeBridge", createdAt: syncedAt.addingTimeInterval(200))
        _ = await fixture.monitor.observe(learnedTerms: [r1, r2], for: fixture.key)
        var rows = await fixture.engine.entries()
        #expect(rows.first { $0.id == entryID }?.engineState(for: fixture.key)?.state == .autoDisabled)

        // User re-approves the quarantined entry; the next evaluation must see
        // zeroed counters and a re-armed manual-edit guard.
        #expect(await fixture.engine.transitionEntry(id: entryID, for: fixture.key, to: .readyToSync))
        _ = await fixture.monitor.observe(learnedTerms: [r1, r2], for: fixture.key)
        let record = await fixture.monitor.monitoringRecord(entryID: entryID, for: fixture.key)
        #expect(record?.reCorrectionTimestamps.isEmpty == true)
        #expect(record?.reverseCorrectionTimestamps.isEmpty == true)
        #expect(record?.lastManualEditAt != nil)
    }

    @Test func monitoringIsInertWhileSyncDisabled() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        await fixture.engine.setAutomaticSyncEnabled(false)
        fixture.transport.resetCalls()

        let syncedAt = fixture.clock.now
        let r1 = LearnedTerm(term: "Different", originalFragment: "KoeBridge", createdAt: syncedAt.addingTimeInterval(100))
        let r2 = LearnedTerm(term: "OtherText", originalFragment: "KoeBridge", createdAt: syncedAt.addingTimeInterval(200))
        let report = await fixture.monitor.observe(learnedTerms: [r1, r2], for: fixture.key)
        #expect(report.monitoringActive == false)
        #expect(report.transitions.isEmpty)
        let rows = await fixture.engine.entries()
        #expect(rows.first { $0.id == entryID }?.engineState(for: fixture.key)?.state == .autoSynced)
        #expect(fixture.transport.calls.isEmpty)
        // Counting is skipped while off (stated choice): no counters accrue.
        let record = await fixture.monitor.monitoringRecord(entryID: entryID, for: fixture.key)
        #expect(record == nil || (record?.reverseCorrectionTimestamps.isEmpty == true))
    }

    @Test func corruptMonitoringStoreFailsSafeCountersResetEntriesUntouched() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        fixture.defaults.set(Data("not-json".utf8), forKey: AmiVoiceDictionarySyncStore.monitoringRecordsKey)
        fixture.defaults.set(Data("not-json".utf8), forKey: AmiVoiceDictionarySyncStore.observedCorrectionsKey)
        fixture.defaults.set(Data("not-json".utf8), forKey: AmiVoiceDictionarySyncStore.snapshotsKey)

        // A store constructed over corrupt values recovers them on load —
        // counters/history reset, entries untouched.
        let recoveredStore = AmiVoiceDictionarySyncStore(defaults: fixture.defaults)
        #expect(recoveredStore.loadMonitoringRecords().isEmpty)
        #expect(recoveredStore.loadObservedCorrections().isEmpty)
        #expect(recoveredStore.loadSnapshots().isEmpty)
        let rows = await fixture.engine.entries()
        #expect(rows.first { $0.id == entryID }?.engineState(for: fixture.key)?.state == .autoSynced)
    }

    @Test func snapshotRecordedPerCompletedSyncWithSentSetAndTrigger() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        _ = try await syncedEntry(fixture, id: UUID(), written: "KoeBridge", createdAt: t0)

        var snapshots = await fixture.engine.syncSnapshots(for: fixture.key)
        #expect(snapshots.count == 1)
        #expect(snapshots[0].trigger == .manualImmediate)
        #expect(snapshots[0].status == .reflected)
        #expect(snapshots[0].entries.map(\.written) == ["KoeBridge"])
        #expect(snapshots[0].profileKey == fixture.key)
        #expect(snapshots[0].profileID != nil)
        #expect(snapshots[0].entries.first?.entryID != nil)
        #expect(snapshots[0].entries.first?.stateAtSend == .readyToSync)

        // Launch-restore trigger gets its own kind on the next send.
        fixture.clock.advance(by: 60)
        fixture.transport.fetchHandler = { [] }
        let launch = await fixture.engine.performLaunchConsistencyPass(for: fixture.key)
        #expect(launch.kind == .success)
        snapshots = await fixture.engine.syncSnapshots(for: fixture.key)
        #expect(snapshots.count == 2)
        #expect(snapshots.first?.trigger == .launchRestore)
        #expect(snapshots.first?.status == .reflected)
    }

    @Test func failedSyncRecordsFailedSnapshotAndLatestReflectedSkipsIt() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        #expect(await fixture.engine.upsertEntry(
            AmiVoiceDictionaryEntry(written: "KoeBridge", createdAt: t0),
            for: fixture.key,
            state: .readyToSync
        ))
        await fixture.engine.setAutomaticSyncEnabled(true)
        fixture.transport.replaceHandler = { _ in throw AmiVoiceDictionaryTransportError.temporary(.network) }
        let failed = await fixture.engine.syncNow(for: fixture.key)
        #expect(failed.kind == .temporaryFailure)

        var snapshots = await fixture.engine.syncSnapshots(for: fixture.key)
        #expect(snapshots.count == 1)
        #expect(snapshots[0].status == .failed)
        #expect(snapshots[0].entries.map(\.written) == ["KoeBridge"])
        #expect(await fixture.engine.latestReflectedSyncSnapshot(for: fixture.key) == nil)

        fixture.clock.advance(by: 60)
        fixture.transport.replaceHandler = nil
        let retried = await fixture.engine.syncNow(for: fixture.key)
        #expect(retried.kind == .success)
        snapshots = await fixture.engine.syncSnapshots(for: fixture.key)
        #expect(snapshots.count == 2)
        let latestReflected = await fixture.engine.latestReflectedSyncSnapshot(for: fixture.key)
        #expect(latestReflected?.status == .reflected)
        #expect(latestReflected?.id == snapshots.first?.id)
    }

    @Test func snapshotRetentionKeepsThirtyNewestPerProfile() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        _ = try await syncedEntry(fixture, id: UUID(), written: "KoeBridge", createdAt: t0)
        let firstSnapshotID = try #require(await fixture.engine.syncSnapshots(for: fixture.key).first?.id)

        for _ in 0..<(AmiVoiceDictionaryMonitoringPolicy.snapshotRetentionLimit + 4) {
            fixture.clock.advance(by: 1)
            let outcome = await fixture.engine.syncNow(for: fixture.key)
            #expect(outcome.kind == .success)
        }
        let snapshots = await fixture.engine.syncSnapshots(for: fixture.key)
        #expect(snapshots.count == AmiVoiceDictionaryMonitoringPolicy.snapshotRetentionLimit)
        #expect(!snapshots.map(\.id).contains(firstSnapshotID))
        #expect(snapshots.first?.createdAt == fixture.clock.now)

        // Other profiles keep an independent history.
        let otherKey = AmiVoiceDictionaryProfileKey(engine: .hybridJapaneseConversation, samplingRate: .rate8k)
        #expect(await fixture.engine.upsertEntry(
            AmiVoiceDictionaryEntry(written: "霧峰システム", spoken: "きりみねしすてむ", createdAt: t0),
            for: otherKey,
            state: .readyToSync
        ))
        _ = await fixture.engine.syncNow(for: otherKey)
        #expect(await fixture.engine.syncSnapshots(for: otherKey).count == 1)
    }

    @Test func rollbackRestoresSetKeepsIgnoredAndAppendsRollbackSnapshot() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let aID = UUID()
        let bID = UUID()
        _ = try await syncedEntry(fixture, id: aID, written: "AlphaWord", createdAt: t0)
        #expect(await fixture.engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: bID, written: "BetaWord", createdAt: t0),
            for: fixture.key,
            state: .readyToSync
        ))
        fixture.clock.advance(by: 60)
        #expect(await fixture.engine.syncNow(for: fixture.key).kind == .success)
        let snapshotAB = try #require(await fixture.engine.latestReflectedSyncSnapshot(for: fixture.key))
        #expect(Set(snapshotAB.entries.map(\.written)) == ["AlphaWord", "BetaWord"])

        // C joins and is later ignored; D is added but never synced.
        let cID = UUID()
        let dID = UUID()
        #expect(await fixture.engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: cID, written: "GammaWord", createdAt: t0),
            for: fixture.key,
            state: .readyToSync
        ))
        fixture.clock.advance(by: 60)
        #expect(await fixture.engine.syncNow(for: fixture.key).kind == .success)
        #expect(await fixture.engine.transitionEntry(id: cID, for: fixture.key, to: .ignored))
        // The ignored-transition spawns an immediate sync; drain it fully so
        // the rollback send below is not blocked by the single-flight gate.
        await drainSyncs(in: fixture, expectedPOSTs: 4)
        #expect(await fixture.engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: dID, written: "DeltaWord", createdAt: t0),
            for: fixture.key,
            state: .readyToSync
        ))
        fixture.transport.resetCalls()

        let outcome = await fixture.engine.rollbackProfile(for: fixture.key, toSnapshotID: snapshotAB.id)
        #expect(outcome.kind == .applied)
        #expect(outcome.restoredEntryCount == 2)
        #expect(outcome.keptIgnoredCount == 0)
        #expect(outcome.archivedEntryCount == 1)

        // The immediate send carried exactly the restored set.
        let posts = fixture.transport.calls.filter { $0.method == "POST" }
        #expect(posts.count == 1)
        #expect(Set(posts[0].payloads.map(\.written)) == ["AlphaWord", "BetaWord"])

        let rows = await fixture.engine.entries()
        #expect(rows.first { $0.id == aID }?.engineState(for: fixture.key)?.state == .autoSynced)
        #expect(rows.first { $0.id == bID }?.engineState(for: fixture.key)?.state == .autoSynced)
        #expect(rows.first { $0.id == dID }?.engineState(for: fixture.key)?.state == .archived)

        // History grew by one rollback snapshot; nothing was rewritten. The
        // four prior snapshots are the three explicit syncs plus the
        // immediate sync spawned by the ignored-transition.
        let snapshots = await fixture.engine.syncSnapshots(for: fixture.key)
        #expect(snapshots.count == 5)
        let rollbackSnapshot = try #require(snapshots.first)
        #expect(rollbackSnapshot.trigger == .rollback)
        #expect(rollbackSnapshot.status == .reflected)
        #expect(rollbackSnapshot.rollbackSourceSnapshotID == snapshotAB.id)
        #expect(Set(rollbackSnapshot.entries.map(\.written)) == ["AlphaWord", "BetaWord"])
        #expect(outcome.rollbackSnapshotID == rollbackSnapshot.id)
        #expect(snapshots.dropFirst().map(\.id).contains(snapshotAB.id))

        // Post-snapshot `ignored` stays ignored: rolling back to the latest
        // snapshot (which contains C) must not revive it — and here C was
        // ignored after snapshotAB, so membership alone does not restore it.
        let snapshotABC = snapshots.first { snapshot in
            Set(snapshot.entries.map(\.written)) == ["AlphaWord", "BetaWord", "GammaWord"]
        }
        if let snapshotABC {
            // C is still ignored after the first rollback, so this transition
            // is a no-op that spawns no extra sync.
            #expect(await fixture.engine.transitionEntry(id: cID, for: fixture.key, to: .ignored))
            fixture.transport.resetCalls()
            let second = await fixture.engine.rollbackProfile(for: fixture.key, toSnapshotID: snapshotABC.id)
            #expect(second.keptIgnoredCount == 1)
            let rowsAfter = await fixture.engine.entries()
            #expect(rowsAfter.first { $0.id == cID }?.engineState(for: fixture.key)?.state == .ignored)
            let secondPosts = fixture.transport.calls.filter { $0.method == "POST" }
            #expect(secondPosts.count == 1)
            #expect(Set(secondPosts[0].payloads.map(\.written)) == ["AlphaWord", "BetaWord"])
        } else {
            Issue.record("expected a snapshot containing GammaWord")
        }
    }

    @Test func rollbackSendFailureLeavesRestoreInPlaceAndNextNormalTriggerRetries() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let aID = UUID()
        _ = try await syncedEntry(fixture, id: aID, written: "AlphaWord", createdAt: t0)
        let snapshotA = try #require(await fixture.engine.latestReflectedSyncSnapshot(for: fixture.key))
        let bID = UUID()
        #expect(await fixture.engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: bID, written: "BetaWord", createdAt: t0),
            for: fixture.key,
            state: .readyToSync
        ))
        fixture.clock.advance(by: 60)
        #expect(await fixture.engine.syncNow(for: fixture.key).kind == .success)

        fixture.transport.replaceHandler = { _ in throw AmiVoiceDictionaryTransportError.temporary(.network) }
        let outcome = await fixture.engine.rollbackProfile(for: fixture.key, toSnapshotID: snapshotA.id)
        #expect(outcome.kind == .appliedReflectionPending)
        #expect(outcome.syncResult == .temporaryFailure)

        // The local restore stands even though the send failed.
        var rows = await fixture.engine.entries()
        let aState = rows.first { $0.id == aID }?.engineState(for: fixture.key)
        #expect(aState?.state == .readyToSync)
        #expect(aState?.dirty == true)
        #expect(rows.first { $0.id == bID }?.engineState(for: fixture.key)?.state == .archived)
        let rollbackSnapshot = try #require(await fixture.engine.syncSnapshots(for: fixture.key).first)
        #expect(rollbackSnapshot.trigger == .rollback)
        #expect(rollbackSnapshot.status == .failed)
        #expect(rollbackSnapshot.rollbackSourceSnapshotID == snapshotA.id)

        // U-04: the next normal trigger retries the pending reflection.
        fixture.transport.replaceHandler = nil
        fixture.transport.resetCalls()
        let retried = await fixture.engine.syncNow(for: fixture.key)
        #expect(retried.kind == .success)
        #expect(Set(fixture.transport.calls.filter { $0.method == "POST" }.last?.payloads.map(\.written) ?? []) == ["AlphaWord"])
        rows = await fixture.engine.entries()
        #expect(rows.first { $0.id == aID }?.engineState(for: fixture.key)?.state == .autoSynced)
    }

    @Test func staleInFlightSyncCannotMarkRestoredSetReflected() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let aID = UUID()
        _ = try await syncedEntry(fixture, id: aID, written: "AlphaWord", createdAt: t0)
        let snapshotA = try #require(await fixture.engine.latestReflectedSyncSnapshot(for: fixture.key))
        let bID = UUID()
        #expect(await fixture.engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: bID, written: "BetaWord", createdAt: t0),
            for: fixture.key,
            state: .readyToSync
        ))

        // Hold the normal sync's POST open, then roll back underneath it.
        let gate = MonitoringAsyncGate()
        let postEntered = LockedFlag()
        fixture.transport.replaceHandler = { payloads in
            postEntered.set()
            await gate.wait()
            return payloads
        }
        let syncEngine = fixture.engine
        let profileKey = fixture.key
        let staleSync = Task { await syncEngine.syncNow(for: profileKey) }
        while !postEntered.isSet {
            try? await Task.sleep(for: .milliseconds(1))
        }

        let outcome = await fixture.engine.rollbackProfile(for: fixture.key, toSnapshotID: snapshotA.id)
        // Single-flight: the rollback send could not run while the stale sync
        // held the profile, so the restored set is a pending reflection.
        #expect(outcome.kind == .appliedReflectionPending)
        gate.open()
        _ = await staleSync.value

        // Revision check: the stale sync's completion must not mark the
        // restored rows autoSynced — their generations moved past the
        // snapshot it captured.
        var rows = await fixture.engine.entries()
        let aState = rows.first { $0.id == aID }?.engineState(for: fixture.key)
        #expect(aState?.state == .readyToSync)
        #expect(aState?.dirty == true)
        #expect(rows.first { $0.id == bID }?.engineState(for: fixture.key)?.state == .archived)

        fixture.transport.replaceHandler = nil
        let retry = await fixture.engine.retryPendingRollbackReflection(for: fixture.key)
        #expect(retry.kind == .success)
        rows = await fixture.engine.entries()
        #expect(rows.first { $0.id == aID }?.engineState(for: fixture.key)?.state == .autoSynced)
    }

    @Test func reverseCorrectionOutsideWindowDoesNotAccumulateOrResync() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        let syncedAt = fixture.clock.now
        let r1 = LearnedTerm(term: "Different", originalFragment: "KoeBridge", createdAt: syncedAt.addingTimeInterval(100))
        let first = await fixture.monitor.observe(learnedTerms: [r1], for: fixture.key)
        #expect(first.transitions.isEmpty)
        #expect(await fixture.monitor.monitoringRecord(entryID: entryID, for: fixture.key)?.reverseCorrectionTimestamps.count == 1)

        // GD-731 AC-07: past the reverse-correction window the first
        // occurrence ages out; a new one must not reach the threshold nor
        // fire the immediate re-sync path.
        fixture.clock.advance(by: AmiVoiceDictionaryMonitoringPolicy.reverseCorrectionWindow + 3_600)
        fixture.transport.resetCalls()
        let r2 = LearnedTerm(term: "OtherText", originalFragment: "KoeBridge", createdAt: fixture.clock.now)
        let report = await fixture.monitor.observe(learnedTerms: [r1, r2], for: fixture.key)
        #expect(report.transitions.isEmpty)
        #expect(await fixture.monitor.monitoringRecord(entryID: entryID, for: fixture.key)?.reverseCorrectionTimestamps.count == 1)
        let rows = await fixture.engine.entries()
        #expect(rows.first { $0.id == entryID }?.engineState(for: fixture.key)?.state == .autoSynced)
        #expect(fixture.transport.calls.filter { $0.method == "POST" }.isEmpty)
    }

    @Test func resetCorrectionTrackingClearsAccumulatedCounters() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        let syncedAt = fixture.clock.now
        let source = LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: t0.addingTimeInterval(-60))
        let c1 = LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: syncedAt.addingTimeInterval(100))
        let r1 = LearnedTerm(term: "Different", originalFragment: "KoeBridge", createdAt: syncedAt.addingTimeInterval(150))
        _ = await fixture.monitor.observe(learnedTerms: [source, c1, r1], for: fixture.key)
        var record = await fixture.monitor.monitoringRecord(entryID: entryID, for: fixture.key)
        #expect(record?.reCorrectionTimestamps.count == 1)
        #expect(record?.reverseCorrectionTimestamps.count == 1)

        // The B-4 hook must clear counters that already accumulated, not only
        // arm the guard on an empty record.
        fixture.clock.advance(by: 60)
        await fixture.monitor.resetCorrectionTracking(entryID: entryID, for: fixture.key)
        record = await fixture.monitor.monitoringRecord(entryID: entryID, for: fixture.key)
        #expect(record?.reCorrectionTimestamps.isEmpty == true)
        #expect(record?.reverseCorrectionTimestamps.isEmpty == true)
        #expect(record?.lastManualEditAt == fixture.clock.now)
    }

    @Test func monitoringRecordPersistsFingerprintNotFragmentText() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        let syncedAt = fixture.clock.now
        let source = LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: t0.addingTimeInterval(-60))
        let c1 = LearnedTerm(term: "KoeBridge", originalFragment: "KoeBride", createdAt: syncedAt.addingTimeInterval(100))
        _ = await fixture.monitor.observe(learnedTerms: [source, c1], for: fixture.key)

        // Pair matching still works through the fingerprint alone.
        let record = try #require(await fixture.monitor.monitoringRecord(entryID: entryID, for: fixture.key))
        #expect(record.sourceTermID == source.id)
        #expect(record.sourcePairFingerprint != nil)
        #expect(record.reCorrectionTimestamps.count == 1)

        // The persisted row carries no fragment text.
        let raw = try #require(fixture.defaults.data(forKey: AmiVoiceDictionarySyncStore.monitoringRecordsKey))
        let persisted = String(decoding: raw, as: UTF8.self)
        #expect(!persisted.contains("KoeBride"))
        #expect(!persisted.contains("originalFragment"))
    }

    @Test func legacyMonitoringRecordWithPlaintextFragmentStillDecodes() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        // Rows written before the fingerprint migration carried the fragment
        // in plaintext; the decoder ignores the dropped key instead of
        // corrupting the whole store.
        let legacyRow: [String: Any] = [
            "entryID": entryID.uuidString,
            "profileKey": [
                "engine": fixture.key.engine.rawValue,
                "samplingRate": fixture.key.samplingRate.rawValue
            ],
            "originalFragment": "KoeBride",
            "reCorrectionTimestamps": [],
            "reverseCorrectionTimestamps": []
        ]
        let data = try JSONSerialization.data(withJSONObject: [legacyRow])
        fixture.defaults.set(data, forKey: AmiVoiceDictionarySyncStore.monitoringRecordsKey)

        // A store constructed over the legacy value decodes it; provenance is
        // simply absent until the next observe re-derives it.
        let reloaded = AmiVoiceDictionarySyncStore(defaults: fixture.defaults)
        let records = reloaded.loadMonitoringRecords()
        #expect(records.count == 1)
        #expect(records.first?.entryID == entryID)
        #expect(records.first?.sourcePairFingerprint == nil)
        #expect(records.first?.sourceTermID == nil)
    }

    @Test func appendSnapshotRecoversAfterCorruptStoreInsteadOfDropping() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        _ = try await syncedEntry(fixture, id: UUID(), written: "KoeBridge", createdAt: t0)

        fixture.defaults.set(Data("not-json".utf8), forKey: AmiVoiceDictionarySyncStore.snapshotsKey)
        let corrupted = AmiVoiceDictionarySyncSnapshot(
            createdAt: t0,
            profileKey: fixture.key,
            trigger: .normal,
            status: .reflected,
            entries: []
        )
        // The first append exposes the conflict: the save fails and the store
        // reloads the value as corrupt. The NEXT append must run the same
        // recovery the load paths do instead of silently dropping snapshots.
        _ = fixture.store.appendSnapshot(corrupted)
        let healed = AmiVoiceDictionarySyncSnapshot(
            createdAt: t0.addingTimeInterval(1),
            profileKey: fixture.key,
            trigger: .normal,
            status: .reflected,
            entries: []
        )
        #expect(fixture.store.appendSnapshot(healed))
        #expect(fixture.store.loadSnapshots().map(\.id) == [healed.id])
    }

    @Test func rollbackToEmptySnapshotRetriesPushEmptyOverwrite() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let aID = UUID()
        _ = try await syncedEntry(fixture, id: aID, written: "AlphaWord", createdAt: t0)

        // A reflected snapshot of the empty set, e.g. left by an earlier
        // delete-all. Rolling back to it must clear the server again.
        let emptySnapshot = AmiVoiceDictionarySyncSnapshot(
            createdAt: t0,
            profileKey: fixture.key,
            trigger: .manualImmediate,
            status: .reflected,
            entries: []
        )
        #expect(fixture.store.appendSnapshot(emptySnapshot))

        fixture.transport.replaceHandler = { _ in throw AmiVoiceDictionaryTransportError.temporary(.network) }
        let outcome = await fixture.engine.rollbackProfile(for: fixture.key, toSnapshotID: emptySnapshot.id)
        #expect(outcome.kind == .appliedReflectionPending)
        #expect(outcome.syncResult == .temporaryFailure)
        let rows = await fixture.engine.entries()
        #expect(rows.first { $0.id == aID }?.engineState(for: fixture.key)?.state == .archived)

        // The failed empty send is the pending-operation record (U-04).
        let pending = try #require(await fixture.engine.syncSnapshots(for: fixture.key).first)
        #expect(pending.status == .failed)
        #expect(pending.trigger == .rollback)
        #expect(pending.entries.isEmpty)

        // The explicit retry still pushes [] — it is not swallowed by the
        // ordinary empty-snapshot guard.
        fixture.transport.replaceHandler = nil
        fixture.transport.resetCalls()
        let retry = await fixture.engine.retryPendingRollbackReflection(for: fixture.key)
        #expect(retry.kind == .success)
        let posts = fixture.transport.calls.filter { $0.method == "POST" }
        #expect(posts.count == 1)
        #expect(posts[0].payloads.isEmpty)
    }

    @Test func loneQuarantineFailedResyncRetryPushesRemoval() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        let syncedAt = fixture.clock.now
        fixture.transport.replaceHandler = { _ in throw AmiVoiceDictionaryTransportError.temporary(.network) }
        fixture.transport.resetCalls()

        let r1 = LearnedTerm(term: "Different", originalFragment: "KoeBridge", createdAt: syncedAt.addingTimeInterval(100))
        let r2 = LearnedTerm(term: "OtherText", originalFragment: "KoeBridge", createdAt: syncedAt.addingTimeInterval(200))
        let report = await fixture.monitor.observe(learnedTerms: [r1, r2], for: fixture.key)
        #expect(report.transitions.count == 1)

        // The immediate U-02 re-sync attempted the empty overwrite and failed.
        let posts = fixture.transport.calls.filter { $0.method == "POST" }
        #expect(posts.count == 1)
        #expect(posts[0].payloads.isEmpty)
        let rows = await fixture.engine.entries()
        #expect(rows.first { $0.id == entryID }?.engineState(for: fixture.key)?.state == .autoDisabled)

        // The failed empty send is the pending-operation record: the backoff
        // retry still pushes the removal.
        fixture.transport.replaceHandler = nil
        fixture.transport.resetCalls()
        let retried = await fixture.engine.syncNow(for: fixture.key, trigger: .retry)
        #expect(retried.kind == .success)
        let retryPosts = fixture.transport.calls.filter { $0.method == "POST" }
        #expect(retryPosts.count == 1)
        #expect(retryPosts[0].payloads.isEmpty)
    }

    @Test func ordinaryEmptySetNeverPostsDeleteAll() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        fixture.transport.resetCalls()

        // fix5 stays intact: the last synced word leaving the set by an
        // ordinary transition must not become a delete-all — no pending
        // empty-overwrite operation was ever recorded.
        #expect(await fixture.engine.transitionEntry(id: entryID, for: fixture.key, to: .ignored))
        // The transition spawns an immediate sync; wait until it finishes.
        for _ in 0..<400 {
            if await !fixture.engine.isSyncInFlight(for: fixture.key),
               await fixture.engine.status(for: fixture.key).lastResult == .noChanges { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        let outcome = await fixture.engine.syncNow(for: fixture.key)
        #expect(outcome.kind == .noChanges)
        #expect(fixture.transport.calls.filter { $0.method == "POST" }.isEmpty)
    }

    @Test func rollbackWhileSyncDisabledMutatesNothing() async throws {
        let fixture = try makeMonitoringFixture(start: t0)
        defer { fixture.cleanup() }
        let entryID = UUID()
        _ = try await syncedEntry(fixture, id: entryID, written: "KoeBridge", createdAt: t0)
        let snapshot = try #require(await fixture.engine.latestReflectedSyncSnapshot(for: fixture.key))
        let snapshotCount = await fixture.engine.syncSnapshots(for: fixture.key).count
        await fixture.engine.setAutomaticSyncEnabled(false)
        fixture.transport.resetCalls()

        // Same contract as deleteAllServerWords: no local mutation and no
        // failed-snapshot append while sync is OFF.
        let outcome = await fixture.engine.rollbackProfile(for: fixture.key, toSnapshotID: snapshot.id)
        #expect(outcome.kind == .disabled)
        let rows = await fixture.engine.entries()
        #expect(rows.first { $0.id == entryID }?.engineState(for: fixture.key)?.state == .autoSynced)
        #expect(await fixture.engine.syncSnapshots(for: fixture.key).count == snapshotCount)
        #expect(fixture.transport.calls.isEmpty)
    }
}

/// Polls until the mock transport has recorded at least `expectedPOSTs` POSTs
/// AND no sync is inside the engine's single-flight section. Used to drain
/// immediate syncs spawned as background tasks before asserting send counts.
private func drainSyncs(in fixture: MonitoringFixture, expectedPOSTs: Int) async {
    for _ in 0..<400 {
        let posts = fixture.transport.calls.filter { $0.method == "POST" }.count
        if posts >= expectedPOSTs, await !fixture.engine.isSyncInFlight(for: fixture.key) { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
    func set() {
        lock.lock()
        value = true
        lock.unlock()
    }
}
