import Foundation
import Testing
@testable import KoeBridgeCore

final class MockAmiVoiceDictionaryTransport: AmiVoiceDictionaryTransport, @unchecked Sendable {
    struct Call {
        var method: String
        var engine: AmiVoiceEngine
        var samplingRate: AmiVoiceDictionarySamplingRate
        var profileID: AmiVoiceProfileID
        var payloads: [AmiVoiceDictionaryWordPayload]
    }

    private let lock = NSLock()
    private var recordedCalls: [Call] = []
    var fetchHandler: (@Sendable () async throws -> [AmiVoiceDictionaryWordPayload])?
    var replaceHandler: (@Sendable ([AmiVoiceDictionaryWordPayload]) async throws -> [AmiVoiceDictionaryWordPayload])?

    var calls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return recordedCalls
    }

    func resetCalls() {
        lock.lock()
        recordedCalls.removeAll()
        lock.unlock()
    }

    func fetchWords(
        engine: AmiVoiceEngine,
        samplingRate: AmiVoiceDictionarySamplingRate,
        profileID: AmiVoiceProfileID,
        apiKey: String
    ) async throws -> [AmiVoiceDictionaryWordPayload] {
        append(Call(method: "GET", engine: engine, samplingRate: samplingRate, profileID: profileID, payloads: []))
        if let fetchHandler { return try await fetchHandler() }
        return []
    }

    func replaceWords(
        engine: AmiVoiceEngine,
        samplingRate: AmiVoiceDictionarySamplingRate,
        profileID: AmiVoiceProfileID,
        apiKey: String,
        payloads: [AmiVoiceDictionaryWordPayload]
    ) async throws -> [AmiVoiceDictionaryWordPayload] {
        append(Call(method: "POST", engine: engine, samplingRate: samplingRate, profileID: profileID, payloads: payloads))
        if let replaceHandler { return try await replaceHandler(payloads) }
        return payloads
    }

    private func append(_ call: Call) {
        lock.lock()
        recordedCalls.append(call)
        lock.unlock()
    }
}

final class RecordedDictionaryHTTPRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []

    var all: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    func append(_ request: URLRequest) {
        lock.lock()
        requests.append(request)
        lock.unlock()
    }
}

struct AmiVoiceDictionarySyncTests {
    @Test func a3cClassificationIgnoresDisplayText() {
        typealias Wire = AmiVoiceDictionaryTransportError
        #expect(Wire.classify(CancellationError()).manualIssue == .cancelled)
        #expect(Wire.classify(URLError(.cancelled)).manualIssue == .cancelled)
        #expect(Wire.classify(URLError(.badURL)).manualIssue == .invalidRequest)
        #expect(Wire.classify(URLError(.badServerResponse)).manualIssue == .malformedResponse)
        #expect(Wire.classify(URLError(.timedOut)) == .temporary(.timeout))
        #expect(Wire.classify(URLError(.networkConnectionLost)) == .temporary(.network))
        struct Pretend: LocalizedError { var errorDescription: String? { "cancelled" } }
        #expect(Wire.classify(Pretend()).manualIssue == .unclassified)
        #expect(Wire.classify(Wire.authentication) == .authentication)
    }

    @Test func a3cStatusBoundariesUseInjectedTransport() async throws {
        typealias Wire = AmiVoiceDictionaryTransportError
        let profile = try #require(AmiVoiceProfileID("kb_fixture"))
        let rows: [(Int, String, Wire?)] = [
            (199, "{}", .temporary(.unexpectedStatus(199))),
            (200, #"{"profilewords":[]}"#, nil),
            (201, #"{"profilewords":[]}"#, nil),
            (299, #"{"profilewords":[]}"#, nil),
            (300, "{}", .temporary(.unexpectedStatus(300))),
            (301, "{}", .temporary(.unexpectedStatus(301))),
            (200, #"{"profilewords":"invalid"}"#, .malformedResponse),
            (400, #"{"message":"invalid unrelated"}"#, .invalidRequest),
            (401, #"{"message":"invalid written: x"}"#, .authentication),
            (403, "{}", .authentication),
            (404, "{}", .profileMissing),
            (412, "{}", .temporary(.unexpectedStatus(412))),
            (413, "{}", .limitExceeded),
            (414, "{}", .temporary(.unexpectedStatus(414))),
            (422, #"{"message":"invalid written: x"}"#, .entryValidation(.init(field: .written, value: "x"))),
            (400, #"{"message":"invalid written:   "}"#, .invalidRequest),
            (422, #"{"message":"invalid written: \u0007"}"#, .invalidRequest),
            (422, "{}", .invalidRequest),
            (429, "{}", .temporary(.serverStatus(429))),
            (499, "{}", .temporary(.unexpectedStatus(499))),
            (500, "{}", .temporary(.serverStatus(500))),
            (501, "{}", .temporary(.serverStatus(501)))
        ]
        for (status, body, expected) in rows {
            let client = AmiVoiceDictionaryAPIClient { request in
                let response = try #require(HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil))
                return (Data(body.utf8), response)
            }
            var actual: Wire?
            do {
                _ = try await client.fetchWords(engine: .e2eJapaneseGeneral, samplingRate: .rate16k,
                                                profileID: profile, apiKey: "fixture")
            } catch let failure as Wire {
                actual = failure
            }
            #expect(actual == expected)
        }
    }

    @Test func a3cManualHoldDoesNotQuarantineRetryOrInventSuccessfulCap() async throws {
        let rows: [(AmiVoiceDictionaryTransportError, AmiVoiceDictionaryManualIssue)] = [
            (.temporary(.cancelled), .cancelled), (.invalidRequest, .invalidRequest),
            (.malformedResponse, .malformedResponse), (.limitExceeded, .requestTooLarge),
            (.temporary(.unexpectedStatus(302)), .unexpectedStatus), (.unclassified, .unclassified)
        ]
        for (failure, issue) in rows {
            let suite = "KoeBridge.A3c." + UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = AmiVoiceDictionarySyncStore(defaults: defaults)
            let wire = MockAmiVoiceDictionaryTransport()
            let key = AmiVoiceDictionaryProfileKey(engine: .e2eJapaneseGeneral)
            let engine = AmiVoiceDictionarySyncEngine(store: store, transport: wire, apiKeyProvider: { "fixture" })
            let added = await engine.upsertEntry(AmiVoiceDictionaryEntry(written: "Fixture"), for: key, state: .readyToSync)
            #expect(added)
            let disabled = await engine.syncNow(for: key)
            #expect(disabled.kind == .disabled)
            #expect(wire.calls.isEmpty)
            await engine.setAutomaticSyncEnabled(true)
            wire.fetchHandler = { throw failure }
            let get = await engine.performLaunchConsistencyPass(for: key)
            #expect(get.kind == .temporaryFailure)
            #expect(wire.calls.map(\.method) == ["GET"])
            let readStatus = await engine.status(for: key)
            #expect(readStatus.manualIssue == issue)
            wire.replaceHandler = { _ in throw failure }
            let post = await engine.resumeManuallyHeldSync(for: key)
            #expect(post.kind == .temporaryFailure)
            #expect(wire.calls.map(\.method) == ["GET", "POST"])
            let held = await engine.status(for: key)
            #expect(held.manualIssue == issue)
            #expect(held.backoffUntil == nil)
            #expect(store.profile(for: key)?.consecutiveTemporaryFailures == 0)
            #expect(held.pendingCount == 1)
            #expect(held.quarantinedCount == 0)
            wire.replaceHandler = nil
            let retried = await engine.resumeManuallyHeldSync(for: key)
            #expect(retried.kind == .success)
            let resumed = await engine.status(for: key)
            #expect(resumed.manualIssue == nil)
            #expect(store.profile(for: key)?.manualIssueCode == nil)
        }
    }

    @Test func a3cOldProfileAndUnknownCodeRemainReadable() throws {
        let key = AmiVoiceDictionaryProfileKey(engine: .e2eJapaneseGeneral)
        let profileID = try #require(AmiVoiceProfileID("kb_fixture"))
        var profile = AmiVoiceDictionaryProfile(key: key, profileID: profileID)
        let legacy = try JSONEncoder().encode(profile)
        #expect(try JSONDecoder().decode(AmiVoiceDictionaryProfile.self, from: legacy) == profile)
        profile.lastResult = .temporaryFailure
        profile.lastErrorClass = .unknown
        profile.manualIssueCode = "later-code"
        let future = try JSONEncoder().encode(profile)
        let read = try JSONDecoder().decode(AmiVoiceDictionaryProfile.self, from: future)
        let status = AmiVoiceDictionarySyncStatus.make(automaticSyncEnabled: true, entries: [], profile: read, key: key)
        #expect(status.manualIssue == .unclassified)
    }

    @Test func a3cConcurrentOperationAndRevocationDuringCancelledFetch() async throws {
        let suite = "KoeBridge.A3c." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AmiVoiceDictionarySyncStore(defaults: defaults)
        let wire = MockAmiVoiceDictionaryTransport()
        let key = AmiVoiceDictionaryProfileKey(engine: .e2eJapaneseGeneral)
        let engine = AmiVoiceDictionarySyncEngine(store: store, transport: wire, apiKeyProvider: { "fixture" })
        let added = await engine.upsertEntry(AmiVoiceDictionaryEntry(written: "Fixture"), for: key, state: .readyToSync)
        #expect(added)
        await engine.setAutomaticSyncEnabled(true)
        wire.fetchHandler = { [weak engine] in
            if let engine {
                let nested = await engine.syncNow(for: key)
                #expect(nested.kind == .alreadyInFlight)
                await engine.setAutomaticSyncEnabled(false)
            }
            throw CancellationError()
        }
        let outcome = await engine.performLaunchConsistencyPass(for: key)
        let status = await engine.status(for: key)
        #expect(outcome.kind == .temporaryFailure)
        #expect(status.manualIssue == .cancelled)
        #expect(status.backoffUntil == nil)
        #expect(!status.automaticSyncEnabled)
        #expect(wire.calls.map(\.method) == ["GET"])
    }

    @Test func a3cEntryValidationQuarantinesWhenConsentTurnsOffDuringPost() async throws {
        let suite = "KoeBridge.A3c." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AmiVoiceDictionarySyncStore(defaults: defaults)
        let wire = MockAmiVoiceDictionaryTransport()
        let key = AmiVoiceDictionaryProfileKey(engine: .e2eJapaneseGeneral)
        let engine = AmiVoiceDictionarySyncEngine(store: store, transport: wire, apiKeyProvider: { "fixture" })
        let added = await engine.upsertEntry(AmiVoiceDictionaryEntry(written: "Fixture"), for: key, state: .readyToSync)
        #expect(added)
        await engine.setAutomaticSyncEnabled(true)
        wire.replaceHandler = { [weak engine] _ in
            await engine?.setAutomaticSyncEnabled(false)
            throw AmiVoiceDictionaryTransportError.entryValidation(.init(field: .written, value: "Fixture"))
        }
        let outcome = await engine.syncNow(for: key)
        let status = await engine.status(for: key)
        #expect(outcome.kind == .disabled)
        #expect(wire.calls.map(\.method) == ["POST"])
        #expect(status.quarantinedCount == 1)
        #expect(status.manualIssue != .cancelled)
    }

    @Test func payloadShapeFullOverwriteAndEmptyDeletePerEngineFamily() async throws {
        let recorder = RecordedDictionaryHTTPRequests()
        let client = AmiVoiceDictionaryAPIClient { request in
            recorder.append(request)
            let body = request.httpBody ?? Data()
            let response = try #require(HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (body, response)
        }
        let profileID = try #require(AmiVoiceProfileID("kb_test_profile"))

        let hybridPayloads = [AmiVoiceDictionaryWordPayload.hybrid(written: "霧峰システム", spoken: "きりみねしすてむ", className: "固有名詞")]
        _ = try await client.replaceWords(
            engine: .hybridJapaneseConversation,
            samplingRate: .rate16k,
            profileID: profileID,
            apiKey: "fixture-key",
            payloads: hybridPayloads
        )
        let hybridRequest = try #require(recorder.all.last)
        #expect(hybridRequest.httpMethod == "POST")
        #expect(hybridRequest.url?.absoluteString == "https://acp-api.amivoice.com/profilewords/-a-general/kb_test_profile?adf=16k")
        #expect(hybridRequest.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
        let hybridBodyData = try #require(hybridRequest.httpBody)
        let hybridBody = try #require(JSONSerialization.jsonObject(with: hybridBodyData) as? [String: Any])
        let hybridRows = try #require(hybridBody["profilewords"] as? [[String: Any]])
        #expect(hybridRows.count == 1)
        #expect(hybridRows[0]["written"] as? String == "霧峰システム")
        #expect(hybridRows[0]["spoken"] as? String == "きりみねしすてむ")
        #expect(hybridRows[0]["classname"] as? String == "固有名詞")
        #expect(hybridRows[0]["alternativewritten"] == nil)
        #expect(hybridRows[0]["biasing"] == nil)

        let e2ePayloads = [AmiVoiceDictionaryWordPayload.e2e(written: "KoeBridge", alternativeWritten: "コエブリッジ", biasing: 0.8)]
        _ = try await client.replaceWords(
            engine: .e2eJapaneseGeneral,
            samplingRate: .rate16k,
            profileID: profileID,
            apiKey: "fixture-key",
            payloads: e2ePayloads
        )
        let e2eBodyData = try #require(recorder.all.last?.httpBody)
        let e2eBody = try #require(JSONSerialization.jsonObject(with: e2eBodyData) as? [String: Any])
        let e2eRows = try #require(e2eBody["profilewords"] as? [[String: Any]])
        #expect(e2eRows.count == 1)
        #expect(e2eRows[0]["written"] as? String == "KoeBridge")
        #expect(e2eRows[0]["alternativewritten"] as? String == "コエブリッジ")
        #expect(e2eRows[0]["biasing"] as? Double == 0.8)
        #expect(e2eRows[0]["spoken"] == nil)
        #expect(e2eRows[0]["classname"] == nil)

        _ = try await client.replaceWords(
            engine: .e2eJapaneseGeneral,
            samplingRate: .rate16k,
            profileID: profileID,
            apiKey: "fixture-key",
            payloads: []
        )
        let emptyBodyData = try #require(recorder.all.last?.httpBody)
        let emptyBody = try #require(JSONSerialization.jsonObject(with: emptyBodyData) as? [String: Any])
        #expect((emptyBody["profilewords"] as? [Any])?.isEmpty == true)
    }

    @Test func perEngineProfileSeparationAndIDRuleEnforcement() throws {
        #expect(AmiVoiceProfileID("__reserved") == nil)
        #expect(AmiVoiceProfileID("has space") == nil)
        #expect(AmiVoiceProfileID("日本語") == nil)
        #expect(AmiVoiceProfileID("valid_profile-1")?.rawValue == "valid_profile-1")

        let uuid = UUID()
        let hybrid16 = AmiVoiceDictionaryProfileKey(engine: .hybridJapaneseConversation, samplingRate: .rate16k)
        let hybrid8 = AmiVoiceDictionaryProfileKey(engine: .hybridJapaneseConversation, samplingRate: .rate8k)
        let e2e16 = AmiVoiceDictionaryProfileKey(engine: .e2eJapaneseGeneral, samplingRate: .rate16k)
        #expect(hybrid16 != hybrid8)
        #expect(hybrid16 != e2e16)
        let id16 = try #require(AmiVoiceDictionarySyncEngine.generatedProfileID(engine: hybrid16.engine, samplingRate: hybrid16.samplingRate, uuid: uuid))
        let id8 = try #require(AmiVoiceDictionarySyncEngine.generatedProfileID(engine: hybrid8.engine, samplingRate: hybrid8.samplingRate, uuid: uuid))
        #expect(id16 != id8)
        #expect(AmiVoiceWire.sanitizeProfileId(id16.rawValue) == id16.rawValue)
        #expect(!id16.rawValue.hasPrefix("__"))
    }

    @Test func successCannotAcknowledgeRecreatedRowWithDifferentPayload() async throws {
        let suite = "KoeBridge.RecreatedRevision." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AmiVoiceDictionarySyncStore(defaults: defaults)
        let transport = MockAmiVoiceDictionaryTransport()
        let engine = AmiVoiceDictionarySyncEngine(store: store, transport: transport, apiKeyProvider: { "fixture" })
        let key = AmiVoiceDictionaryProfileKey(engine: .e2eJapaneseGeneral, samplingRate: .rate16k)
        let id = UUID()
        let first = AmiVoiceDictionaryEntry(id: id, written: "First")
        #expect(await engine.upsertEntry(first, for: key, state: .readyToSync))
        await engine.setAutomaticSyncEnabled(true)
        transport.replaceHandler = { payloads in
            let old = try #require(store.loadEntries().first)
            try #require(store.removeVocabularyEntries([id]))
            let new = AmiVoiceDictionaryEntry(id: id, written: "Second", engineStates: old.engineStates)
            try #require(store.saveEntries([new]))
            return payloads
        }
        #expect(await engine.syncNow(for: key).kind == .success)
        let state = store.loadEntries().first?.engineState(for: key)
        #expect(state?.state == .readyToSync)
        #expect(state?.dirty == true)
        #expect(state?.lastSyncedAt == nil)
        #expect(transport.calls.count == 1)
        transport.replaceHandler = nil
        #expect(await engine.syncNow(for: key, trigger: .retry).kind == .success)
        #expect(transport.calls.count == 2)
        #expect(transport.calls.last?.payloads.map(\.written) == ["Second"])
        #expect(store.loadEntries().first?.engineState(for: key)?.state == .autoSynced)
    }

    @Test func serverValidationRejectionQuarantinesOnlyBadEntryAndResyncsRest() async throws {
        let suite = "KoeBridge.AmiVoiceSync." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AmiVoiceDictionarySyncStore(defaults: defaults)
        let transport = MockAmiVoiceDictionaryTransport()
        let engine = AmiVoiceDictionarySyncEngine(store: store, transport: transport, apiKeyProvider: { "fixture-key" })
        let key = AmiVoiceDictionaryProfileKey(engine: .e2eJapaneseGeneral, samplingRate: .rate16k)
        let goodID = UUID()
        let badID = UUID()
        #expect(await engine.upsertEntry(AmiVoiceDictionaryEntry(id: goodID, written: "KoeBridge"), for: key, state: .readyToSync))
        #expect(await engine.upsertEntry(AmiVoiceDictionaryEntry(id: badID, written: "BadWord"), for: key, state: .readyToSync))
        await engine.setAutomaticSyncEnabled(true)
        transport.replaceHandler = { payloads in
            if payloads.contains(where: { $0.written == "BadWord" }) {
                throw AmiVoiceDictionaryTransportError.entryValidation(
                    AmiVoiceDictionaryEntryRejection(field: .written, value: "BadWord")
                )
            }
            return payloads
        }

        let outcome = await engine.syncNow(for: key)
        #expect(outcome.kind == .success)
        #expect(outcome.quarantinedCount == 1)
        let calls = transport.calls.filter { $0.method == "POST" }
        #expect(calls.count == 2)
        #expect(calls[0].payloads.map(\.written).contains("BadWord"))
        #expect(calls[1].payloads.map(\.written) == ["KoeBridge"])
        let rows = await engine.entries()
        #expect(rows.first { $0.id == badID }?.engineState(for: key)?.state == .syncFailed)
        #expect(rows.first { $0.id == goodID }?.engineState(for: key)?.state == .autoSynced)
        let status = await engine.status(for: key)
        #expect(status.quarantinedCount == 1)
        #expect(status.activeProfileID != nil)
    }

    @Test func launchPassRestoresFullSnapshotWhenServerProfileIsEmpty() async throws {
        let suite = "KoeBridge.AmiVoiceSync." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AmiVoiceDictionarySyncStore(defaults: defaults)
        let transport = MockAmiVoiceDictionaryTransport()
        let engine = AmiVoiceDictionarySyncEngine(store: store, transport: transport, apiKeyProvider: { "fixture-key" })
        let key = AmiVoiceDictionaryProfileKey(engine: .hybridJapaneseConversation, samplingRate: .rate16k)
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(written: "霧峰システム", spoken: "きりみねしすてむ"),
            for: key,
            state: .readyToSync
        ))
        await engine.setAutomaticSyncEnabled(true)
        let initial = await engine.syncNow(for: key)
        #expect(initial.kind == .success)
        transport.resetCalls()
        transport.fetchHandler = { [] }

        let outcome = await engine.performLaunchConsistencyPass(for: key)
        #expect(outcome.kind == .success)
        #expect(outcome.uploadedCount == 1)
        let methods = transport.calls.map(\.method)
        #expect(methods == ["GET", "POST"])
        #expect(transport.calls.last?.payloads.count == 1)
        #expect(transport.calls.last?.payloads.first?.written == "霧峰システム")
    }

    @Test func optInOffMakesEveryEntryPointZeroTransportCalls() async throws {
        let suite = "KoeBridge.AmiVoiceSync." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AmiVoiceDictionarySyncStore(defaults: defaults)
        let transport = MockAmiVoiceDictionaryTransport()
        let engine = AmiVoiceDictionarySyncEngine(store: store, transport: transport, apiKeyProvider: { "fixture-key" })
        let key = AmiVoiceDictionaryProfileKey(engine: .e2eJapaneseGeneral, samplingRate: .rate16k)
        #expect(!store.automaticSyncEnabled)
        #expect(await engine.upsertEntry(AmiVoiceDictionaryEntry(written: "KoeBridge"), for: key, state: .readyToSync))
        await engine.scheduleDebouncedSync(for: key)
        let manual = await engine.syncNow(for: key)
        let launch = await engine.performLaunchConsistencyPass(for: key)
        let delete = await engine.deleteAllServerWords(for: key)
        #expect(manual.kind == .disabled)
        #expect(launch.kind == .disabled)
        #expect(delete.kind == .disabled)
        #expect(transport.calls.isEmpty)
    }

    @Test func recognitionProfileReferenceIsConditionalAndOffPathByteIdentical() throws {
        let key = AmiVoiceDictionaryProfileKey(engine: .e2eJapaneseGeneral, samplingRate: .rate16k)
        let profileID = try #require(AmiVoiceProfileID("kb_test_profile"))
        var entry = AmiVoiceDictionaryEntry(written: "KoeBridge")
        entry.updateEngineState(for: key) { state in
            state.state = .autoSynced
            state.dirty = false
        }
        let profile = AmiVoiceDictionaryProfile(key: key, profileID: profileID)

        #expect(AmiVoiceDictionarySyncPolicy.recognitionProfileID(
            automaticSyncEnabled: false,
            entries: [entry],
            profile: profile,
            key: key
        ) == nil)
        #expect(AmiVoiceDictionarySyncPolicy.recognitionProfileID(
            automaticSyncEnabled: true,
            entries: [entry],
            profile: nil,
            key: key
        ) == nil)
        #expect(AmiVoiceDictionarySyncPolicy.recognitionProfileID(
            automaticSyncEnabled: true,
            entries: [entry],
            profile: profile,
            key: key
        ) == profileID.rawValue)

        let offCommand = AmiVoiceWire.startCommand(
            engine: .e2eJapaneseGeneral,
            profileWords: ["KoeBridge"],
            profileId: nil
        )
        #expect(offCommand == #"s LSB16K -a2-ja-general resultUpdatedInterval=300 profileWords="KoeBridge""#)
        let onCommand = AmiVoiceWire.startCommand(
            engine: .e2eJapaneseGeneral,
            profileWords: ["KoeBridge"],
            profileId: profileID.rawValue
        )
        #expect(onCommand == "s LSB16K -a2-ja-general resultUpdatedInterval=300 profileId=:kb_test_profile")
    }

    @Test func launchPassRestoresFullSnapshotWhenServerProfileIsMissingAndReturnsNoChangesWhenMatching() async throws {
        let suite = "KoeBridge.AmiVoiceSync." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AmiVoiceDictionarySyncStore(defaults: defaults)
        let transport = MockAmiVoiceDictionaryTransport()
        let engine = AmiVoiceDictionarySyncEngine(store: store, transport: transport, apiKeyProvider: { "fixture-key" })
        let key = AmiVoiceDictionaryProfileKey(engine: .hybridJapaneseConversation, samplingRate: .rate16k)
        await engine.setAutomaticSyncEnabled(true)

        // Fresh empty local + empty server must stay .noChanges with GET only.
        transport.fetchHandler = { [] }
        let emptyPass = await engine.performLaunchConsistencyPass(for: key)
        #expect(emptyPass.kind == .noChanges)
        #expect(transport.calls.map(\.method) == ["GET"])

        let upserted = await engine.upsertEntry(
            AmiVoiceDictionaryEntry(written: "霧峰システム", spoken: "きりみねしすてむ"),
            for: key,
            state: .readyToSync
        )
        #expect(upserted)
        let initial = await engine.syncNow(for: key)
        #expect(initial.kind == .success)

        // Matching server state stays .noChanges with GET only.
        transport.resetCalls()
        let expectedPayload = AmiVoiceDictionaryWordPayload.hybrid(written: "霧峰システム", spoken: "きりみねしすてむ")
        transport.fetchHandler = { [expectedPayload] }
        let matchingPass = await engine.performLaunchConsistencyPass(for: key)
        #expect(matchingPass.kind == .noChanges)
        #expect(transport.calls.map(\.method) == ["GET"])

        // 404 profileMissing restores full snapshot.
        transport.resetCalls()
        transport.fetchHandler = { throw AmiVoiceDictionaryTransportError.profileMissing }
        let restored = await engine.performLaunchConsistencyPass(for: key)
        #expect(restored.kind == .success)
        #expect(restored.uploadedCount == 1)
        #expect(transport.calls.map(\.method) == ["GET", "POST"])
        #expect(transport.calls.last?.payloads.first?.written == "霧峰システム")
    }

    @Test func retryAfterFailedLaunchRestoreStillUploadsFullSnapshot() async throws {
        let suite = "KoeBridge.AmiVoiceSync." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AmiVoiceDictionarySyncStore(defaults: defaults)
        let transport = MockAmiVoiceDictionaryTransport()
        let engine = AmiVoiceDictionarySyncEngine(store: store, transport: transport, apiKeyProvider: { "fixture-key" })
        let key = AmiVoiceDictionaryProfileKey(engine: .hybridJapaneseConversation, samplingRate: .rate16k)
        let upserted = await engine.upsertEntry(
            AmiVoiceDictionaryEntry(written: "霧峰システム", spoken: "きりみねしすてむ"),
            for: key,
            state: .readyToSync
        )
        #expect(upserted)
        await engine.setAutomaticSyncEnabled(true)
        let initial = await engine.syncNow(for: key)
        #expect(initial.kind == .success)

        transport.resetCalls()
        transport.fetchHandler = { [] }
        transport.replaceHandler = { _ in throw AmiVoiceDictionaryTransportError.temporary(.network) }
        let failedLaunch = await engine.performLaunchConsistencyPass(for: key)
        #expect(failedLaunch.kind == .temporaryFailure)
        #expect(transport.calls.map(\.method) == ["GET", "POST"])

        transport.resetCalls()
        transport.replaceHandler = nil
        let retried = await engine.syncNow(for: key, trigger: .retry)
        #expect(retried.kind == .success)
        #expect(retried.uploadedCount == 1)
        #expect(transport.calls.map(\.method) == ["POST"])
        #expect(transport.calls.last?.payloads.first?.written == "霧峰システム")
    }

    @Test func unattributedServerRejectionIsolatesOneEntryAndResyncsRest() async throws {
        let suite = "KoeBridge.AmiVoiceSync." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AmiVoiceDictionarySyncStore(defaults: defaults)
        let transport = MockAmiVoiceDictionaryTransport()
        let engine = AmiVoiceDictionarySyncEngine(store: store, transport: transport, apiKeyProvider: { "fixture-key" })
        let key = AmiVoiceDictionaryProfileKey(engine: .e2eJapaneseGeneral, samplingRate: .rate16k)
        let badID = UUID()
        let goodID = UUID()
        // The error body is unparsable, so nothing can be attributed. The oldest
        // dirty ready entry is isolated and the retried POST carries the rest.
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: badID, written: "BadWord", createdAt: Date(timeIntervalSince1970: 1_000)),
            for: key,
            state: .readyToSync
        ))
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: goodID, written: "KoeBridge", createdAt: Date(timeIntervalSince1970: 2_000)),
            for: key,
            state: .readyToSync
        ))
        await engine.setAutomaticSyncEnabled(true)
        transport.replaceHandler = { payloads in
            if payloads.contains(where: { $0.written == "BadWord" }) {
                throw AmiVoiceDictionaryTransportError.entryValidation(nil)
            }
            return payloads
        }

        let outcome = await engine.syncNow(for: key)
        #expect(outcome.kind == .success)
        #expect(outcome.quarantinedCount == 1)
        let posts = transport.calls.filter { $0.method == "POST" }
        #expect(posts.count == 2)
        #expect(Set(posts[0].payloads.map(\.written)) == ["BadWord", "KoeBridge"])
        #expect(posts[1].payloads.map(\.written) == ["KoeBridge"])
        let rows = await engine.entries()
        #expect(rows.first { $0.id == badID }?.engineState(for: key)?.state == .syncFailed)
        #expect(rows.first { $0.id == badID }?.engineState(for: key)?.lastErrorDetail
            == "unattributed validation rejection (isolation)")
        #expect(rows.first { $0.id == goodID }?.engineState(for: key)?.state == .autoSynced)
        let status = await engine.status(for: key)
        #expect(status.quarantinedCount == 1)
        #expect(status.pendingReviewCount == 0)
    }

    @Test func unattributableRejectionNeverPostsIdenticalFailingSetTwice() async throws {
        let suite = "KoeBridge.AmiVoiceSync." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AmiVoiceDictionarySyncStore(defaults: defaults)
        let transport = MockAmiVoiceDictionaryTransport()
        let engine = AmiVoiceDictionarySyncEngine(store: store, transport: transport, apiKeyProvider: { "fixture-key" })
        let key = AmiVoiceDictionaryProfileKey(engine: .e2eJapaneseGeneral, samplingRate: .rate16k)
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(written: "AlphaWord", createdAt: Date(timeIntervalSince1970: 1_000)),
            for: key,
            state: .readyToSync
        ))
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(written: "BetaWord", createdAt: Date(timeIntervalSince1970: 2_000)),
            for: key,
            state: .readyToSync
        ))
        await engine.setAutomaticSyncEnabled(true)
        transport.replaceHandler = { _ in
            throw AmiVoiceDictionaryTransportError.entryValidation(nil)
        }

        let first = await engine.syncNow(for: key)
        #expect(first.kind == .validationFailed)
        let second = await engine.syncNow(for: key)
        #expect(second.kind == .validationFailed)
        let third = await engine.syncNow(for: key, trigger: .retry)
        #expect(third.kind == .validationFailed)

        // Each attempt posts a strictly smaller set; once everything is quarantined
        // the sync stops posting instead of repeating a set that already failed.
        let signatures = transport.calls
            .filter { $0.method == "POST" }
            .map { $0.payloads.map(\.written).sorted().joined(separator: ",") }
        #expect(signatures == ["AlphaWord,BetaWord", "BetaWord"])
        let rows = await engine.entries()
        #expect(rows.allSatisfy { $0.engineState(for: key)?.state == .syncFailed })
        #expect(await engine.status(for: key).quarantinedCount == 2)
    }

    @Test func isolationPrefersUnprotectedEntriesOverProtectedOnes() async throws {
        let suite = "KoeBridge.AmiVoiceSync." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AmiVoiceDictionarySyncStore(defaults: defaults)
        let transport = MockAmiVoiceDictionaryTransport()
        let engine = AmiVoiceDictionarySyncEngine(store: store, transport: transport, apiKeyProvider: { "fixture-key" })
        let key = AmiVoiceDictionaryProfileKey(engine: .e2eJapaneseGeneral, samplingRate: .rate16k)
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(
                written: "ProtectedWord",
                isProtected: true,
                createdAt: Date(timeIntervalSince1970: 1_000)
            ),
            for: key,
            state: .readyToSync
        ))
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(written: "PlainWord", createdAt: Date(timeIntervalSince1970: 2_000)),
            for: key,
            state: .readyToSync
        ))
        await engine.setAutomaticSyncEnabled(true)
        transport.replaceHandler = { payloads in
            if payloads.contains(where: { $0.written == "ProtectedWord" }) {
                throw AmiVoiceDictionaryTransportError.entryValidation(nil)
            }
            return payloads
        }

        let outcome = await engine.syncNow(for: key)
        #expect(outcome.kind == .validationFailed)
        let posts = transport.calls.filter { $0.method == "POST" }
        // The unprotected entry is isolated first, so the older protected entry is
        // the only one left for the second attempt.
        #expect(posts.allSatisfy { $0.payloads.contains { payload in payload.written == "ProtectedWord" } })
        #expect(posts.last?.payloads.map(\.written) == ["ProtectedWord"])
        let rows = await engine.entries()
        #expect(rows.allSatisfy { $0.engineState(for: key)?.state == .syncFailed })
    }

    @Test func hybridSpokenMustBeKanaAndPendingReviewIsCountedSeparately() async throws {
        #expect(throws: AmiVoiceDictionaryValidationFailure.invalidSpoken) {
            try AmiVoiceDictionaryValidator.payload(
                for: AmiVoiceDictionaryEntry(written: "KoeBridge", spoken: "KoeBridge"),
                engine: .hybridJapaneseConversation
            )
        }
        #expect(throws: AmiVoiceDictionaryValidationFailure.invalidSpoken) {
            try AmiVoiceDictionaryValidator.payload(
                for: AmiVoiceDictionaryEntry(written: "KoeBridge", spoken: "こえぶりっじ2"),
                engine: .hybridJapaneseConversation
            )
        }
        let kana = try AmiVoiceDictionaryValidator.payload(
            for: AmiVoiceDictionaryEntry(written: "霧峰システム", spoken: "きりみねしすてむ"),
            engine: .hybridJapaneseConversation
        )
        #expect(kana.spoken == "きりみねしすてむ")
        let katakana = try AmiVoiceDictionaryValidator.payload(
            for: AmiVoiceDictionaryEntry(written: "コエブリッジ", spoken: "コーエブリッジ"),
            engine: .hybridJapaneseConversation
        )
        #expect(katakana.spoken == "コーエブリッジ")
        // E2E entries carry no spoken field and are unaffected.
        let e2e = try AmiVoiceDictionaryValidator.payload(
            for: AmiVoiceDictionaryEntry(written: "KoeBridge", spoken: "KoeBridge"),
            engine: .e2eJapaneseGeneral
        )
        #expect(e2e.spoken == nil)

        let suite = "KoeBridge.AmiVoiceSync." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AmiVoiceDictionarySyncStore(defaults: defaults)
        let transport = MockAmiVoiceDictionaryTransport()
        let engine = AmiVoiceDictionarySyncEngine(store: store, transport: transport, apiKeyProvider: { "fixture-key" })
        let key = AmiVoiceDictionaryProfileKey(engine: .hybridJapaneseConversation, samplingRate: .rate16k)
        let entryID = UUID()
        #expect(await engine.upsertEntry(
            AmiVoiceDictionaryEntry(id: entryID, written: "BadEntry", spoken: "BadEntry"),
            for: key,
            state: .readyToSync
        ))
        await engine.setAutomaticSyncEnabled(true)
        let outcome = await engine.syncNow(for: key)
        #expect(outcome.kind == .validationFailed)
        #expect(transport.calls.isEmpty)
        let rows = await engine.entries()
        #expect(rows.first { $0.id == entryID }?.engineState(for: key)?.state == .pendingReview)
        let status = await engine.status(for: key)
        #expect(status.pendingReviewCount == 1)
        #expect(status.quarantinedCount == 0)
    }

    @Test func corruptPersistedStoreRecoversOnNextSyncInsteadOfStoreFailure() async throws {
        let suite = "KoeBridge.AmiVoiceSync." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let corrupt = Data("not-json".utf8)
        defaults.set(corrupt, forKey: AmiVoiceDictionarySyncStore.entriesKey)
        defaults.set(corrupt, forKey: AmiVoiceDictionarySyncStore.profilesKey)
        let store = AmiVoiceDictionarySyncStore(defaults: defaults)
        let transport = MockAmiVoiceDictionaryTransport()
        let engine = AmiVoiceDictionarySyncEngine(store: store, transport: transport, apiKeyProvider: { "fixture-key" })
        let key = AmiVoiceDictionaryProfileKey(engine: .e2eJapaneseGeneral, samplingRate: .rate16k)
        await engine.setAutomaticSyncEnabled(true)

        // The undecodable values are dropped on load instead of wedging the store.
        #expect(store.loadEntries().isEmpty)
        #expect(store.loadProfiles().isEmpty)
        #expect(await engine.upsertEntry(AmiVoiceDictionaryEntry(written: "KoeBridge"), for: key, state: .readyToSync))
        let outcome = await engine.syncNow(for: key)
        #expect(outcome.kind == .success)
        #expect(outcome.uploadedCount == 1)
        #expect(await engine.entries().count == 1)
    }
}
