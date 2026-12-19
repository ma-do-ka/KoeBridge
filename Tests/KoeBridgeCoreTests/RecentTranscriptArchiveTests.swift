import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Testing
@testable import KoeBridgeCore

struct RecentTranscriptArchiveTests {
    @Test func linkedAncestorNeverSuppliesOrRedirectsHistory() throws {
        let root = temporaryArchiveURL().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("parent")
        let url = parent.appendingPathComponent("nested/history.json")
        var store = try RecentTranscriptArchive(fileURL: url)
        let row = TranscriptRecord(engine: "fixture", text: "synthetic", isPartial: false, delivery: .reviewRequired)
        try store.insert(row)
        let committed = try Data(contentsOf: url)
        let moved = root.appendingPathComponent("prior")
        try FileManager.default.moveItem(at: parent, to: moved)
        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: moved)
        let held = TranscriptHistoryStore(fileURL: url)
        #expect(held.loadOutcome == .failed)
        #expect(throws: (any Error).self) { try store.deleteAll() }
        #expect(try Data(contentsOf: moved.appendingPathComponent("nested/history.json")) == committed)
        let other = parent.appendingPathComponent("new/history.json")
        #expect(throws: (any Error).self) { try RecentTranscriptArchive(fileURL: other) }
        #expect(!FileManager.default.fileExists(atPath: moved.appendingPathComponent("new").path))
    }

    @Test func linkedLeafHoldsHistoryWithoutPublishingOverIt() throws {
        let url = temporaryArchiveURL()
        let root = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        var archive = try RecentTranscriptArchive(fileURL: url)
        let row = TranscriptRecord(engine: "fixture", text: "synthetic", isPartial: false, delivery: .reviewRequired)
        try archive.insert(row)
        let peer = root.appendingPathComponent("peer")
        let original = try Data(contentsOf: url)
        try FileManager.default.linkItem(at: url, to: peer)
        #expect(throws: (any Error).self) { try RecentTranscriptArchive(fileURL: url) }
        #expect(throws: (any Error).self) { try archive.deleteAll() }
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: peer)
        #expect(throws: (any Error).self) { try RecentTranscriptArchive(fileURL: url) }
        #expect(throws: (any Error).self) { try archive.deleteAll() }
        #expect(try Data(contentsOf: peer) == original)
    }

    @Test func interruptedPublicationKeepsLastCommitAndDiscardsOnlyItsOwnStage() throws {
        let url = temporaryArchiveURL()
        let root = url.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        var archive = try RecentTranscriptArchive(fileURL: url)
        let row = TranscriptRecord(engine: "fixture", text: "synthetic", isPartial: false, delivery: .pending)
        try archive.insert(row)
        let stage = root.appendingPathComponent("." + url.lastPathComponent + ".koebridge-partial")
        let unrelated = root.appendingPathComponent(".other.koebridge-partial")
        try Data("[]".utf8).write(to: stage)
        try Data([1]).write(to: unrelated)
        let recovered = TranscriptHistoryStore(fileURL: url)
        #expect(recovered.entries.first?.id == row.id)
        #expect(recovered.entries.first?.delivery == .interruptedDelivery)
        #expect(!FileManager.default.fileExists(atPath: stage.path))
        #expect(try Data(contentsOf: unrelated) == Data([1]))
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        // A non-file collision must fail before publication, preserving history.
        let committed = try Data(contentsOf: url)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try archive.deleteAll() }
        #expect(try Data(contentsOf: url) == committed)
    }

    @Test func savesInExistingDirectoryWithPrivateFilePermissions() throws {
        let url = temporaryArchiveURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        var store = try RecentTranscriptArchive(fileURL: url)
        let record = TranscriptRecord(engine: "Gemini", text: "test", isPartial: false, delivery: .pending)
        try store.insert(record)
        let reloaded = try RecentTranscriptArchive(fileURL: url)
        #expect(reloaded.entries == [record])
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    #if os(macOS)
    @Test func folderChmodFailureStillReturnsUsableDescriptor() throws {
        let directory = temporaryArchiveURL().deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let immutable = chflags(directory.path, UInt32(UF_IMMUTABLE)) == 0
        defer { _ = chflags(directory.path, 0) }
        try #require(immutable)
        let descriptor = try ArchiveDirectory.descriptor(directory, create: true)
        defer { _ = close(descriptor) }
        var info = stat()
        #expect(fstat(descriptor, &info) == 0)
        #expect(info.st_mode & S_IFMT == S_IFDIR)
        #expect(info.st_uid == geteuid())
    }
    #endif

    @Test func outOfOrderRecognitionStillShowsNewestRecordingFirst() throws {
        let url = temporaryArchiveURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var store = try RecentTranscriptArchive(fileURL: url)
        let earlier = TranscriptRecord(recordedAt: Date(timeIntervalSince1970: 10), engine: "Gemini",
                                       text: "A", isPartial: false, delivery: .pending)
        let later = TranscriptRecord(recordedAt: Date(timeIntervalSince1970: 20), engine: "Gemini",
                                     text: "B", isPartial: false, delivery: .pending)
        try store.insert(later)
        try store.insert(earlier)
        #expect(store.entries.map(\.text) == ["B", "A"])
        #expect(try RecentTranscriptArchive(fileURL: url).entries.map(\.text) == ["B", "A"])
    }

    @Test func failedDiskUpdateRetainsActualDeliveryInMemory() throws {
        let url = temporaryArchiveURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var store = try RecentTranscriptArchive(fileURL: url)
        let record = TranscriptRecord(engine: "Gemini", text: "入力済み", isPartial: false, delivery: .pending)
        try store.insert(record)
        // Replacing the destination with a directory deterministically makes
        // the next atomic file write fail even when tests run as an administrator.
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) {
            try store.updateDelivery(id: record.id, to: .verifiedInserted, detail: "反映を確認")
        }
        #expect(store.entries.first?.delivery == .verifiedInserted)
        #expect(store.entries.first?.deliveryDetail == "反映を確認")
    }

    @Test func referencedAudioIDsIncludesPersistedAndFailedWriteWorkingCopies() throws {
        let url = temporaryArchiveURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let date = Date(timeIntervalSince1970: 1)
        let audio = TranscriptRecord.AudioAsset(relativeFileName: "persisted.wav", pcmByteCount: 4,
                                                recordedAt: date, expiresAt: date.addingTimeInterval(60))
        let workingAudio = TranscriptRecord.AudioAsset(relativeFileName: "working.wav", pcmByteCount: 4,
                                                       recordedAt: date, expiresAt: date.addingTimeInterval(60))
        var archive = try RecentTranscriptArchive(fileURL: url)
        var persistedOnly = TranscriptRecord(engine: "fixture", text: "persisted",
                                             isPartial: false, delivery: .reviewRequired)
        persistedOnly.audioAsset = audio
        let workingOnly = TranscriptRecord(engine: "fixture", text: "working",
                                           isPartial: false, delivery: .reviewRequired)
        try archive.insert(persistedOnly)
        try archive.insert(workingOnly)

        var history = TranscriptHistoryStore(fileURL: url)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)

        history.updateAudio(persistedOnly.id, asset: nil, reason: "failed write")
        history.updateAudio(workingOnly.id, asset: workingAudio)

        #expect(history.entries.first(where: { $0.id == persistedOnly.id })?.audioAsset == nil)
        #expect(history.entries.first(where: { $0.id == workingOnly.id })?.audioAsset == workingAudio)
        #expect(history.referencedAudioIDs == Set([persistedOnly.id, workingOnly.id]))
    }

    private func temporaryArchiveURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("KoeBridgeTests-\(UUID().uuidString)")
            .appendingPathComponent("recent-transcripts.json")
    }

    @Test func persistsNewestMaximumAcrossRestarts() throws {
        let url = temporaryArchiveURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var store = try RecentTranscriptArchive(fileURL: url)
        for i in 0..<(RecentTranscriptArchive.maximumRecords + 2) {
            try store.insert(TranscriptRecord(engine: "Gemini", text: "文章\(i)",
                                              isPartial: false, delivery: .pending))
        }
        #expect(store.entries.count == RecentTranscriptArchive.maximumRecords)
        #expect(store.entries.first?.text == "文章\(RecentTranscriptArchive.maximumRecords + 1)")
        #expect(store.entries.last?.text == "文章2")
        let restored = try RecentTranscriptArchive(fileURL: url)
        #expect(restored.entries == store.entries)
    }

    @Test func deliveryStatusPersistsAndPartialIsRecoverable() throws {
        let url = temporaryArchiveURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var store = try RecentTranscriptArchive(fileURL: url)
        let partial = TranscriptRecord(engine: "Apple", text: "一部だけ", isPartial: true,
                                       delivery: .recognitionInterrupted)
        try store.insert(partial)
        try store.updateDelivery(id: partial.id, to: .blockedFocus)
        let restored = try RecentTranscriptArchive(fileURL: url)
        #expect(restored.entries.first?.text == "一部だけ")
        #expect(restored.entries.first?.isPartial == true)
        #expect(restored.entries.first?.delivery == .blockedFocus)
    }

    @Test func deletionOnlyAffectsSelectedRecord() throws {
        let url = temporaryArchiveURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var store = try RecentTranscriptArchive(fileURL: url)
        let first = TranscriptRecord(engine: "Gemini", text: "先", isPartial: false,
                                     delivery: .attemptedUnconfirmed)
        let second = TranscriptRecord(engine: "Gemini", text: "後", isPartial: false,
                                      delivery: .attemptedUnconfirmed)
        try store.insert(first)
        try store.insert(second)
        try store.delete(id: first.id)
        #expect(store.entries.map(\.text) == ["後"])
        try store.deleteAll()
        #expect(try RecentTranscriptArchive(fileURL: url).entries.isEmpty)
    }

    @Test func emptyRecordIsNotStored() throws {
        let url = temporaryArchiveURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var store = try RecentTranscriptArchive(fileURL: url)
        try store.insert(TranscriptRecord(engine: "Gemini", text: " \n ",
                                          isPartial: true, delivery: .recognitionInterrupted))
        #expect(store.entries.isEmpty)
    }

    @Test func corruptDataIsNotSilentlyOverwritten() throws {
        let url = temporaryArchiveURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let broken = Data("not-json".utf8)
        try broken.write(to: url)
        #expect(throws: (any Error).self) { try RecentTranscriptArchive(fileURL: url) }
        #expect(try Data(contentsOf: url) == broken)
    }

    @Test func historyIsPrivateAtFilesystemLevel() throws {
        let url = temporaryArchiveURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        var store = try RecentTranscriptArchive(fileURL: url)
        try store.insert(TranscriptRecord(engine: "Gemini", text: "機密性テスト", isPartial: false,
                                          delivery: .attemptedUnconfirmed))
        let folder = try FileManager.default.attributesOfItem(atPath: url.deletingLastPathComponent().path)
        let file = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((folder[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        #expect((file[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }
}
