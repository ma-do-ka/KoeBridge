import Foundation
#if os(macOS)
import Darwin
#endif
import Testing
@testable import KoeBridgeCore

struct PersistenceRecoveryTests {
    private func root() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("KoeBridgeStores-\(UUID().uuidString)")
    }

    private func engine(at: Date) -> EngineUsageSample {
        EngineUsageSample(at: at, engine: .gemini, audioSeconds: 2, outcome: .success)
    }

    private func token(at: Date) -> GeminiTokenSample {
        GeminiTokenSample(at: at, usage: GeminiTokenUsage(promptTokens: 12, responseTokens: 3, totalTokens: 15))
    }

    @Test func usageRetriesAllFailedWritesWithoutLosingOrDuplicatingSamples() throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let blockedParent = directory.appendingPathComponent("data")
        let url = blockedParent.appendingPathComponent("usage.json")
        var store = UsageMonitorStore(fileURL: url)
        try Data("blocks directory creation".utf8).write(to: blockedParent)
        let now = Date()
        let engines = (0..<3).map { engine(at: now.addingTimeInterval(Double($0 - 3))) }
        let tokens = (0..<3).map { token(at: now.addingTimeInterval(Double($0 - 3))) }

        store.append(engineEvents: [engines[0]], tokenEvents: [tokens[0]], now: now)
        store.append(engineEvents: [engines[1]], tokenEvents: [tokens[1]], now: now)
        #expect(store.problem == "利用統計を保存できません。元のファイルは保持しています：利用状況に失敗しました。時間をおいてもう一度お試しください。")
        #expect(store.engineEvents == Array(engines.prefix(2)))
        #expect(store.tokenEvents == Array(tokens.prefix(2)))

        try FileManager.default.removeItem(at: blockedParent)
        store.append(engineEvents: [engines[2]], tokenEvents: [tokens[2]], now: now)
        #expect(store.problem.isEmpty)
        #expect(store.engineEvents == engines)
        #expect(store.tokenEvents == tokens)
        let saved = try UsageMonitorArchive(fileURL: url)
        #expect(saved.engineEvents == engines)
        #expect(saved.tokenEvents == tokens)
    }

    @Test func clearingUsageAlsoClearsUnwrittenSamples() throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let blockedParent = directory.appendingPathComponent("data")
        let url = blockedParent.appendingPathComponent("usage.json")
        var store = UsageMonitorStore(fileURL: url)
        try Data("blocks directory creation".utf8).write(to: blockedParent)
        let now = Date()
        store.append(engineEvents: [engine(at: now)], tokenEvents: [token(at: now)], now: now)
        #expect(!store.problem.isEmpty)
        try FileManager.default.removeItem(at: blockedParent)
        store.deleteAll()
        #expect(store.problem.isEmpty)
        #expect(store.engineEvents.isEmpty)
        #expect(store.tokenEvents.isEmpty)

        let afterClear = engine(at: now)
        store.append(engineEvents: [afterClear], tokenEvents: [], now: now)
        let saved = try UsageMonitorArchive(fileURL: url)
        #expect(saved.engineEvents == [afterClear])
        #expect(saved.tokenEvents.isEmpty)
    }

    @Test func failedUsageDeletionRetainsUnwrittenSamplesForRecovery() throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let blockedParent = directory.appendingPathComponent("data")
        let url = blockedParent.appendingPathComponent("usage.json")
        var store = UsageMonitorStore(fileURL: url)
        try Data("blocks directory creation".utf8).write(to: blockedParent)
        let now = Date()
        let before = engine(at: now.addingTimeInterval(-1))
        store.append(engineEvents: [before], tokenEvents: [], now: now)
        store.deleteAll()
        #expect(store.problem == "利用統計を削除できません：利用状況に失敗しました。時間をおいてもう一度お試しください。")
        #expect(store.engineEvents == [before])

        try FileManager.default.removeItem(at: blockedParent)
        let after = engine(at: now)
        store.append(engineEvents: [after], tokenEvents: [], now: now)
        #expect(try UsageMonitorArchive(fileURL: url).engineEvents == [before, after])
    }

    @Test func corruptUsageIsPreservedAndMemoryOnlySamplesRespectRetention() throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("usage.json")
        let damaged = Data("unreadable old usage".utf8)
        try damaged.write(to: url)
        var store = UsageMonitorStore(fileURL: url)
        #expect(store.problem == "利用統計を読み込めません。元のデータは保持しています：利用状況に失敗しました。時間をおいてもう一度お試しください。")
        let now = Date()
        let valid = engine(at: now)
        let stale = engine(at: now.addingTimeInterval(-31 * 86_400))
        let future = engine(at: now.addingTimeInterval(120))
        store.append(engineEvents: [stale, valid, future], tokenEvents: [], now: now)
        #expect(store.engineEvents == [valid])
        store.deleteAll()
        #expect(!store.problem.isEmpty)
        #expect(store.engineEvents == [valid])
        #expect(try Data(contentsOf: url) == damaged)

        try Data(repeating: 0, count: UsageMonitorArchive.maximumFileBytes + 1).write(to: url)
        let oversized = UsageMonitorStore(fileURL: url)
        #expect(oversized.problem.contains(UsageMonitorArchive.ArchiveError.tooLarge.errorDescription!))
    }

    @Test func pendingHistoryFromPreviousLaunchIsMarkedInterrupted() throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.json")
        var archive = try RecentTranscriptArchive(fileURL: url)
        let pending = TranscriptRecord(engine: "Gemini", text: "前回の入力", isPartial: false, delivery: .pending)
        let delivered = TranscriptRecord(engine: "Apple", text: "入力済み", isPartial: false, delivery: .verifiedInserted)
        try archive.insert(pending)
        try archive.insert(delivered)
        let store = TranscriptHistoryStore(fileURL: url)
        #expect(store.problem.isEmpty)
        #expect(store.entries.first(where: { $0.id == pending.id })?.delivery == .interruptedDelivery)
        #expect(store.entries.first(where: { $0.id == pending.id })?.deliveryDetail?.isEmpty == false)
        #expect(store.entries.first(where: { $0.id == delivered.id })?.delivery == .verifiedInserted)
        #expect(try RecentTranscriptArchive(fileURL: url).entries == store.entries)
    }

    @Test func pendingRowsWithPriorDetailRecoverIndividuallyOnLaunch() throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.json")
        var archive = try RecentTranscriptArchive(fileURL: url)
        for detail: String? in [nil, "prior status"] {
            var row = TranscriptRecord(engine: "test", text: "fixture", isPartial: false, delivery: .pending)
            row.deliveryDetail = detail
            try archive.insert(row)
        }
        let store = TranscriptHistoryStore(fileURL: url)
        #expect(store.loadOutcome == .loaded && store.entries.count == 2)
        for row in store.entries {
            #expect(row.delivery == .interruptedDelivery)
            #expect(row.deliveryDetail?.contains("再送の前に") == true)
        }
        #expect(try RecentTranscriptArchive(fileURL: url).entries == store.entries)
    }

    @Test func byteBudgetEvictsOldestAndRejectedResultsDoNotPoisonLaterSaves() throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.json")
        var history = TranscriptHistoryStore(fileURL: url)
        let budget = RecentTranscriptArchive.maximumFileBytes
        // Measure a fixed-date record's JSON overhead to fill the archive to its exact byte cap.
        let date = Date(timeIntervalSinceReferenceDate: 10)
        history.remember("a", isPartial: false, delivery: .blockedFocus, engine: "test", recordedAt: date)
        let overhead = try Data(contentsOf: url).count - 1
        history.deleteAll()
        let large = String(repeating: "a", count: budget - overhead)
        let first = history.remember(large, isPartial: false, delivery: .blockedFocus, engine: "test", recordedAt: date)
        #expect(history.isSaved(first))
        #expect(try Data(contentsOf: url).count == budget)
        let fullID = try #require(first)
        history.updateDelivery(fullID, to: .verifiedInserted, detail: "delivery grew past the byte cap")
        #expect(!history.isSaved(fullID))
        #expect(history.entries.first?.delivery == .verifiedInserted)
        #expect(try RecentTranscriptArchive(fileURL: url).entries.first?.delivery == .blockedFocus)
        let remembered = history.remember("normal", isPartial: false, delivery: .blockedFocus, engine: "test")
        let second = try #require(remembered)
        #expect(history.isSaved(second))
        #expect(!history.isSaved(first))
        let oversized = String(repeating: "x", count: budget + 1)
        let before = try Data(contentsOf: url)
        let rejected = history.remember(oversized, isPartial: false, delivery: .blockedFocus, engine: "test")
        #expect(!history.isSaved(rejected))
        #expect(history.rejectedResult?.recordID == rejected)
        let appended = history.appendRetranscription(second, result: .init(engine: "test", text: oversized))
        #expect(!appended)
        #expect(history.rejectedResult?.text.count == oversized.count)
        #expect(try Data(contentsOf: url) == before)
        let next = history.remember("next", isPartial: false, delivery: .blockedFocus, engine: "test")
        #expect(history.isSaved(next))
        #expect(try RecentTranscriptArchive(fileURL: url).entries.map(\.id) == [next, second])
        let retried = history.appendRetranscription(second, result: .init(engine: "test", text: "short"))
        #expect(retried)
        #expect(try RecentTranscriptArchive(fileURL: url).entries.last?.retranscriptions.last?.text == "short")
    }

    @Test func historyWriteFailureRetainsTextAndActualDeliveryUntilNextSave() throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let blockedParent = directory.appendingPathComponent("data")
        let url = blockedParent.appendingPathComponent("history.json")
        var store = TranscriptHistoryStore(fileURL: url)
        try Data("blocks directory creation".utf8).write(to: blockedParent)
        let now = Date()
        let rememberedID = store.remember("失われてはいけない文", isPartial: false, delivery: .pending,
                                          engine: "Gemini", recordedAt: now.addingTimeInterval(-1))
        let firstID = try #require(rememberedID)
        store.updateDelivery(firstID, to: .verifiedInserted, detail: "入力を確認")
        store.updateDelivery(UUID(), to: .blockedFocus)
        #expect(store.problem == "履歴の状態更新に失敗しました：履歴に失敗しました。時間をおいてもう一度お試しください。")
        #expect(store.entries.first?.text == "失われてはいけない文")
        #expect(store.entries.first?.delivery == .verifiedInserted)

        try FileManager.default.removeItem(at: blockedParent)
        store.remember("続く文", isPartial: false, delivery: .automaticPasteDisabled,
                       engine: "Apple", recordedAt: now)
        #expect(store.problem.isEmpty)
        let saved = try RecentTranscriptArchive(fileURL: url)
        #expect(saved.entries.map(\.text) == ["続く文", "失われてはいけない文"])
        #expect(saved.entries.last?.delivery == .verifiedInserted)
        #expect(saved.entries.last?.deliveryDetail == "入力を確認")
    }

    @Test func referencedAudioIDsIncludePersistedAndWorkingAudioUntilNextSuccessfulSave() throws {
        let directory = root()
        let files = FileManager.default
        defer { try? files.removeItem(at: directory) }
        let url = directory.appendingPathComponent("history.json")
        let backup = directory.appendingPathComponent("saved.json")

        func asset(for record: TranscriptRecord) -> TranscriptRecord.AudioAsset {
            .init(relativeFileName: record.id.uuidString + ".wav", pcmByteCount: 4,
                  recordedAt: record.recordedAt, expiresAt: record.recordedAt.addingTimeInterval(3600))
        }
        func audioIDs(in rows: [TranscriptRecord]) -> Set<UUID> {
            Set(rows.filter { $0.audioAsset != nil }.map(\.id))
        }

        var a = TranscriptRecord(engine: "test", text: "A", isPartial: false, delivery: .verifiedInserted)
        let b = TranscriptRecord(engine: "test", text: "B", isPartial: false, delivery: .blockedFocus)
        a.audioAsset = asset(for: a)
        var archive = try RecentTranscriptArchive(fileURL: url)
        try archive.insert(a)
        try archive.insert(b)
        var store = TranscriptHistoryStore(fileURL: url)
        try #require(Set(store.entries.map(\.id)) == Set([a.id, b.id]))
        #expect(store.referencedAudioIDs == Set([a.id]))

        // A directory at the archive path rejects writes without relying on permissions.
        try files.moveItem(at: url, to: backup)
        try files.createDirectory(at: url, withIntermediateDirectories: false)
        store.updateAudio(a.id, asset: nil)
        #expect(!store.problem.isEmpty)
        store.updateAudio(b.id, asset: asset(for: b))
        #expect(!store.problem.isEmpty)
        #expect(store.unsavedIDs == Set([a.id, b.id]))
        #expect(audioIDs(in: store.entries) == Set([b.id]))
        let saved = try RecentTranscriptArchive(fileURL: backup)
        #expect(audioIDs(in: saved.entries) == Set([a.id]))
        #expect(store.referencedAudioIDs == Set([a.id, b.id]))

        try files.removeItem(at: url)
        try files.moveItem(at: backup, to: url)
        store.updateDelivery(b.id, to: .verifiedInserted)
        #expect(store.problem.isEmpty)
        #expect(store.referencedAudioIDs == Set([b.id]))
        let reloaded = TranscriptHistoryStore(fileURL: url)
        #expect(audioIDs(in: reloaded.entries) == Set([b.id]))
        #expect(reloaded.referencedAudioIDs == store.referencedAudioIDs)
    }

    @Test func corruptHistoryAllowsBoundedRecoveryWithoutOverwritingOriginal() throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("history.json")
        let damaged = Data("unreadable old history".utf8)
        try damaged.write(to: url)
        var store = TranscriptHistoryStore(fileURL: url)
        let now = Date()
        let total = RecentTranscriptArchive.maximumRecords + 2
        for index in (0..<total).reversed() {
            store.remember("文章\(index)", isPartial: true, delivery: .recognitionInterrupted,
                           engine: "Apple", recordedAt: now.addingTimeInterval(Double(index - total)))
        }
        #expect(store.problem == "履歴を読み込めません（元のファイルは保持しています）：履歴に失敗しました。時間をおいてもう一度お試しください。")
        #expect(store.entries.count == RecentTranscriptArchive.maximumRecords)
        #expect(store.entries.first?.text == "文章\(RecentTranscriptArchive.maximumRecords + 1)")
        #expect(store.entries.last?.text == "文章2")
        let id = try #require(store.entries.first?.id)
        store.updateDelivery(id, to: .blockedFocus)
        #expect(store.entries.first?.delivery == .blockedFocus)
        store.delete(id)
        #expect(store.entries.count == RecentTranscriptArchive.maximumRecords - 1)
        store.deleteAll()
        #expect(store.entries.isEmpty)
        #expect(try Data(contentsOf: url) == damaged)

        try Data(repeating: 0, count: RecentTranscriptArchive.maximumFileBytes + 1).write(to: url)
        let oversized = TranscriptHistoryStore(fileURL: url)
        #expect(oversized.problem.contains(RecentTranscriptArchive.ArchiveError.tooLarge.errorDescription!))
    }
}

// MARK: - Usage recovery after an initial read failure

extension PersistenceRecoveryTests {
    @Test func restoredUsageMergesRetainedSamplesOnceAfterRepeatedReadFailures() throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("usage.json")
        let now = Date()
        let earlier = now.addingTimeInterval(-120)
        let expiring = earlier.addingTimeInterval(-Double(UsageMonitorArchive.retentionDays) * 86_400 + 60)
        let oldEngine = engine(at: earlier.addingTimeInterval(-1))
        let oldToken = token(at: earlier.addingTimeInterval(-1))
        var original = try UsageMonitorArchive(fileURL: url)
        try original.append(engineEvents: [engine(at: expiring), oldEngine],
                            tokenEvents: [token(at: expiring), oldToken], now: earlier)
        let restored = try Data(contentsOf: url)
        let damaged = Data("invalid usage".utf8)
        try damaged.write(to: url)
        var store = UsageMonitorStore(fileURL: url)
        #expect(!store.problem.isEmpty)

        let pendingEngine = engine(at: earlier)
        let pendingToken = token(at: earlier.addingTimeInterval(1))
        store.append(engineEvents: [engine(at: expiring), pendingEngine],
                     tokenEvents: [token(at: expiring)], now: earlier)
        #expect(try Data(contentsOf: url) == damaged)
        store.append(engineEvents: [], tokenEvents: [pendingToken], now: now)
        #expect(try Data(contentsOf: url) == damaged)
        store.deleteAll()
        #expect(store.problem.contains("削除"))
        #expect(store.engineEvents == [pendingEngine])
        #expect(store.tokenEvents == [pendingToken])
        #expect(try Data(contentsOf: url) == damaged)

        // Loading the restored file also prunes its expired rows.
        try restored.write(to: url, options: .atomic)
        let freshEngine = engine(at: now)
        let freshToken = token(at: now)
        store.append(engineEvents: [freshEngine], tokenEvents: [freshToken], now: now)
        let engines = [oldEngine, pendingEngine, freshEngine]
        let tokens = [oldToken, pendingToken, freshToken]
        #expect(store.problem.isEmpty)
        #expect(store.engineEvents == engines)
        #expect(store.tokenEvents == tokens)
        let saved = try UsageMonitorArchive(fileURL: url)
        #expect(saved.engineEvents == engines)
        #expect(saved.tokenEvents == tokens)

        let next = token(at: now.addingTimeInterval(1))
        store.append(engineEvents: [], tokenEvents: [next], now: next.at)
        let reopened = UsageMonitorStore(fileURL: url)
        #expect(reopened.problem.isEmpty)
        #expect(reopened.engineEvents == engines)
        #expect(reopened.tokenEvents == tokens + [next])
    }

    @Test func restoredUsageDoesNotReplayAlreadyWrittenIDs() throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("usage.json")
        try Data("invalid usage".utf8).write(to: url)
        var store = UsageMonitorStore(fileURL: url)
        let now = Date()
        let pendingEngine = engine(at: now)
        let pendingToken = token(at: now)
        store.append(engineEvents: [pendingEngine], tokenEvents: [pendingToken], now: now)

        // Model a snapshot already on disk when setting permissions failed after atomic write.
        let backup = directory.appendingPathComponent("backup.json")
        var written = try UsageMonitorArchive(fileURL: backup)
        try written.append(engineEvents: [pendingEngine], tokenEvents: [pendingToken], now: now)
        try Data(contentsOf: backup).write(to: url, options: .atomic)
        let distinctEngine = engine(at: now)
        let distinctToken = token(at: now)
        store.append(engineEvents: [distinctEngine], tokenEvents: [distinctToken], now: now)
        #expect(store.problem.isEmpty)
        let saved = try UsageMonitorArchive(fileURL: url)
        #expect(saved.engineEvents == [pendingEngine, distinctEngine])
        #expect(saved.tokenEvents == [pendingToken, distinctToken])
    }
}

extension PersistenceRecoveryTests {
    @Test func usageRetryWithOnlyWrittenIDsLeavesSnapshotUntouched() throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let parent = directory.appendingPathComponent("data")
        let url = parent.appendingPathComponent("usage.json")
        var store = UsageMonitorStore(fileURL: url)
        try Data("blocked".utf8).write(to: parent)
        let now = Date()
        let attempt = engine(at: now)
        let usage = token(at: now)
        store.append(engineEvents: [attempt, attempt], tokenEvents: [usage, usage], now: now)
        #expect(!store.problem.isEmpty)
        #expect(store.engineEvents == [attempt])
        #expect(store.tokenEvents == [usage])

        try FileManager.default.removeItem(at: parent)
        var written = try UsageMonitorArchive(fileURL: url)
        try written.append(engineEvents: [attempt], tokenEvents: [usage], now: now)
        // Trailing whitespace is valid JSON and would disappear on re-encoding.
        var original = try Data(contentsOf: url)
        original.append(0x0A)
        try original.write(to: url, options: .atomic)
        store.append(engineEvents: [], tokenEvents: [], now: now)
        #expect(store.problem.isEmpty)
        store.append(engineEvents: [attempt], tokenEvents: [usage], now: now)
        #expect(store.engineEvents == [attempt])
        #expect(store.tokenEvents == [usage])
        #expect(try Data(contentsOf: url) == original)
    }

    #if os(macOS)
    @Test(arguments: [false, true])
    func failedUsageRecoveryCannotDeleteOrRecreateTheOriginal(_ tryDeletion: Bool) throws {
        let directory = root()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("usage.json")
        let now = Date()
        let old = engine(at: now.addingTimeInterval(-2))
        var original = try UsageMonitorArchive(fileURL: url)
        try original.append(engineEvents: [old], tokenEvents: [], now: now)
        let restored = try Data(contentsOf: url)
        let damaged = Data("invalid usage".utf8)
        try damaged.write(to: url)
        var store = UsageMonitorStore(fileURL: url)
        let pending = engine(at: now.addingTimeInterval(-1))
        store.append(engineEvents: [pending], tokenEvents: [], now: now)
        #expect(store.problem.contains("読み込めません"))

        try restored.write(to: url, options: .atomic)
        do {
            try #require(chflags(url.path, UInt32(UF_IMMUTABLE)) == 0)
            defer { _ = chflags(url.path, 0) }
            store.append(engineEvents: [], tokenEvents: [], now: now)
            #expect(store.problem.contains("保存できません"))
            #expect(store.engineEvents == [old, pending])
            #expect(try Data(contentsOf: url) == restored)
        }
        if tryDeletion {
            try damaged.write(to: url, options: .atomic)
            store.deleteAll()
            #expect(store.problem.contains("削除"))
            #expect(try Data(contentsOf: url) == damaged)
        }

        try FileManager.default.removeItem(at: url)
        let fresh = token(at: now)
        store.append(engineEvents: [], tokenEvents: [fresh], now: now)
        #expect(!store.problem.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(store.engineEvents == [old, pending])
        #expect(store.tokenEvents == [fresh])

        // Only the newly restored original and pending rows may be committed.
        let replacement = engine(at: now.addingTimeInterval(-3))
        var repaired = try UsageMonitorArchive(fileURL: url)
        try repaired.append(engineEvents: [replacement], tokenEvents: [], now: now)
        store.append(engineEvents: [], tokenEvents: [], now: now)
        #expect(store.problem.isEmpty)
        let saved = try UsageMonitorArchive(fileURL: url)
        #expect(saved.engineEvents == [replacement, pending])
        #expect(saved.tokenEvents == [fresh])
    }

    @Test func matchingUsageIDsRequirePrivatePermissionsBeforeRecoverySucceeds() throws {
        let directory = root()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: directory) }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("usage.json")
        try Data("invalid usage".utf8).write(to: url)
        var store = UsageMonitorStore(fileURL: url)
        let now = Date()
        let attempt = engine(at: now)
        let usage = token(at: now)
        store.append(engineEvents: [attempt], tokenEvents: [usage], now: now)

        // Model an atomic write that committed every ID but left the mode too broad.
        try fm.removeItem(at: url)
        var written = try UsageMonitorArchive(fileURL: url)
        try written.append(engineEvents: [attempt], tokenEvents: [usage], now: now)
        var original = try Data(contentsOf: url)
        original.append(0x0A)
        try original.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: url.path)
        func mode() throws -> Int? {
            let attributes = try fm.attributesOfItem(atPath: url.path)
            return (attributes[.posixPermissions] as? NSNumber)?.intValue
        }
        do {
            try #require(chflags(url.path, UInt32(UF_IMMUTABLE)) == 0)
            defer { _ = chflags(url.path, 0) }
            store.append(engineEvents: [], tokenEvents: [], now: now)
            #expect(store.problem.contains("保存できません"))
            #expect(try mode() == 0o644)
            #expect(store.engineEvents == [attempt])
            #expect(store.tokenEvents == [usage])
        }
        store.append(engineEvents: [], tokenEvents: [], now: now)
        #expect(store.problem.isEmpty)
        #expect(try mode() == 0o600)
        #expect(try Data(contentsOf: url) == original)
        #expect(store.engineEvents == [attempt])
        #expect(store.tokenEvents == [usage])
    }
    #endif
}
