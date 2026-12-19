#if os(macOS)
import Foundation
import Darwin
import Testing
import KoeBridgeCore
@testable import KoeBridge

@MainActor struct DiagnosticWriterTests {
    @Test func failureDiagnosticWritesOnlyOperationAndNumericCode() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DiagnosticFileStore(fileURL: root.appendingPathComponent("main"))
        let writer = DiagnosticWriter(main: store, microphone: store)
        let error = NSError(domain: "fixture-domain", code: 17,
            userInfo: [NSLocalizedDescriptionKey: "fixture-private-description", NSFilePathErrorKey: "fixture-private-file"])
        DiagnosticLog.record({ DiagnosticLogPolicy.failure("updater aborted", error: error) },
                             enabled: { true }, writer: writer)
        writer.flush()
        let persisted = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(persisted.contains("updater aborted; code=17"))
        #expect(!persisted.contains("fixture-"))
    }

    @Test func orderedMirrorsAndRotationMatchSynchronousStores() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        @Sendable nonisolated func store(_ name: String) -> DiagnosticFileStore {
            DiagnosticFileStore(fileURL: root.appendingPathComponent(name), maximumFileBytes: 512,
                                maximumGenerations: 8)
        }
        let writer = DiagnosticWriter(main: store("main"), microphone: store("mic"))
        let prefix = "mic_start v=1 capture=00000000-0000-0000-0000-000000000000 build=84 explicit=0"
        let trace = MicrophonePreparationDiagnostics(clock: { 0 }) { entry in
            let lines = entry.logLines(prefix: prefix)
            let original = prefix + " " + entry.rendered
            if DiagnosticLogPolicy.sanitizedEvent(original) != nil {
                #expect(lines == [original])
            } else {
                #expect(lines.count > 1)
                #expect(lines.allSatisfy { DiagnosticLogPolicy.sanitizedEvent($0) == $0 })
                let fields = lines.flatMap { $0.split(separator: " ").dropFirst(7) }
                #expect(fields == Array(entry.rendered.split(separator: " ").dropFirst()))
            }
            MainActor.assumeIsolated {
                writer.append(lines, mirrored: true, at: .distantPast)
            }
            try! store("expected-main").appendBatch(lines, at: .distantPast)
            try! store("expected-mic").appendBatch(lines, at: .distantPast)
        }
        trace.begin(.engineStart)
        trace.noteChurn(epoch: 2)
        for i in 0..<80 {
            let date = Date(timeIntervalSince1970: Double(i))
            let lines = ["event \(i)", "detail \(i)"]
            writer.append(lines, mirrored: i.isMultiple(of: 3), at: date)
            try store("expected-main").appendBatch(lines, at: date)
            if i.isMultiple(of: 3) { try store("expected-mic").appendBatch(lines, at: date) }
        }
        writer.flush()
        for name in ["main", "mic"] {
            for suffix in [""] + (1...7).map({ ".\($0)" }) {
                let actual = try? Data(contentsOf: root.appendingPathComponent(name + suffix))
                let reference = try? Data(contentsOf: root.appendingPathComponent("expected-" + name + suffix))
                #expect(actual == reference)
            }
        }
        try writer.deleteAll()
        #expect(!FileManager.default.fileExists(atPath: store("mic").fileURL.path))
    }
}

@MainActor struct RetainedAudioStoreTests {
    @Test func linkedAncestorHoldsReadWriteSweepAndClearIncludingMissingLeaf() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var history = TranscriptHistoryStore(fileURL: root.appendingPathComponent("history.json"))
        history.remember("synthetic", isPartial: false, delivery: .reviewRequired, engine: "fixture")
        let row = try #require(history.entries.first)
        let branch = root.appendingPathComponent("branch")
        let store = RetainedAudioStore(directory: branch.appendingPathComponent("nested/audio"))
        store.write(pcm: Data([1, 0]), record: row, history: &history)
        let source = try store.prepareRead(row.id, history: &history)
        let target = root.appendingPathComponent("prior")
        try FileManager.default.moveItem(at: branch, to: target)
        try FileManager.default.createSymbolicLink(at: branch, withDestinationURL: target)
        #expect(throws: RetainedAudioStore.ReplayError.retryableRead) { try source.load() }
        let held = store.sweep(history: &history, now: .distantFuture)
        #expect(held.contains(row.id))
        store.clear(history: &history)
        #expect(!store.countsKnown && !store.sweepIsReusable)
        #expect(history.entries.first?.audioAsset == nil)
        let original = target.appendingPathComponent("nested/audio").appendingPathComponent(source.file.lastPathComponent)
        #expect(try PCM16WAV.extractPCM(Data(contentsOf: original)) == Data([1, 0]))
        let other = RetainedAudioStore(directory: branch.appendingPathComponent("new/audio"))
        let next = history.remember("synthetic2", isPartial: false, delivery: .reviewRequired, engine: "fixture")
        let nextRow = try #require(history.entries.first { $0.id == next })
        other.write(pcm: Data([2, 0]), record: nextRow, history: &history)
        #expect(!other.countsKnown)
        #expect(!FileManager.default.fileExists(atPath: target.appendingPathComponent("new").path))
        #expect(history.entries.first { $0.id == next }?.audioAsset == nil)
    }

    @Test func relaunchRepairsPreAndPostPublicationWindowsWithoutReplaying() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("history.json")
        var history = TranscriptHistoryStore(fileURL: url)
        history.remember("synthetic", isPartial: false, delivery: .reviewRequired, engine: "fixture")
        let row = try #require(history.entries.first)
        let directory = root.appendingPathComponent("audio")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let file = directory.appendingPathComponent(row.id.uuidString + ".wav")
        let stage = directory.appendingPathComponent(".retained-" + UUID().uuidString + ".wav")
        let pcm = Data([1, 0])
        let bytes = try PCM16WAV.encode(pcm)
        // A process exited after staging or WAV rename but before the JSON commit.
        try bytes.write(to: file)
        try bytes.write(to: stage)
        let store = RetainedAudioStore(directory: directory)
        history = TranscriptHistoryStore(fileURL: url)
        store.reconcileAtLaunch(history: &history, retentionEnabled: true)
        #expect(store.countsKnown && store.fileCount == 0)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(!FileManager.default.fileExists(atPath: stage.path))
        #expect(history.entries.first == row)
        store.write(pcm: pcm, record: row, history: &history)
        let asset = try #require(history.entries.first?.audioAsset)
        // A repeated write of the same length must not silently change the bytes.
        store.write(pcm: Data([2, 0]), record: row, history: &history)
        #expect(try Data(contentsOf: file) == bytes)
        history = TranscriptHistoryStore(fileURL: url)
        store.reconcileAtLaunch(history: &history, retentionEnabled: true)
        #expect(history.entries.first?.audioAsset == asset)
        #expect(store.countsKnown && store.fileCount == 1)
        // A process exited after unlink but before clearing its JSON reference.
        try FileManager.default.removeItem(at: file)
        history = TranscriptHistoryStore(fileURL: url)
        store.reconcileAtLaunch(history: &history, retentionEnabled: true)
        let final = TranscriptHistoryStore(fileURL: url)
        #expect(final.entries.first?.id == row.id && final.entries.first?.delivery == row.delivery)
        #expect(final.entries.first?.text == row.text && final.entries.first?.audioAsset == nil)
        #expect(final.entries.first?.audioUnavailableReason != nil)
        #expect(store.countsKnown && store.fileCount == 0)
    }

    @Test func unknownKindAndCaseVariantDoNotBecomeAnOrdinaryAssetOrOrphan() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var history = TranscriptHistoryStore(fileURL: root.appendingPathComponent("history.json"))
        let store = RetainedAudioStore(directory: root.appendingPathComponent("audio"))
        history.remember("synthetic", isPartial: false, delivery: .reviewRequired, engine: "fixture", kind: "Meeting ")
        let unknown = try #require(history.entries.first)
        store.write(pcm: Data([1, 0]), record: unknown, history: &history)
        #expect(history.entries.first?.audioAsset == nil)
        let id = history.remember("synthetic2", isPartial: false, delivery: .reviewRequired, engine: "fixture")
        let row = try #require(history.entries.first { $0.id == id })
        store.write(pcm: Data([1, 0]), record: row, history: &history)
        let file = store.directory.appendingPathComponent(row.id.uuidString + ".wav")
        let bytes = try Data(contentsOf: file)
        let variant = store.directory.appendingPathComponent(row.id.uuidString + ".WAV")
        try FileManager.default.removeItem(at: file)
        try bytes.write(to: variant)
        let held = store.sweep(history: &history)
        #expect(held.contains(row.id) && !store.countsKnown)
        #expect(try Data(contentsOf: variant) == bytes)
        #expect(history.entries.first { $0.id == id }?.audioAsset != nil)
    }

    @Test func savesInExistingDirectoryWithPrivateFilePermissions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RetainedAudioStore(directory: root.appendingPathComponent("audio"))
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        var history = TranscriptHistoryStore(fileURL: root.appendingPathComponent("history.json"))
        history.remember("text", isPartial: false, delivery: .reviewRequired, engine: "test")
        let record = try #require(history.entries.first)
        let pcm = Data([1, 0])
        store.write(pcm: pcm, record: record, history: &history)
        let file = store.directory.appendingPathComponent(record.id.uuidString + ".wav")
        #expect(history.entries.first?.audioAsset?.relativeFileName == file.lastPathComponent)
        #expect(try Data(contentsOf: file) == PCM16WAV.encode(pcm))
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(store.countsKnown && store.fileCount == 1 && store.bytesUsed == pcm.count + 44)
    }

    @Test func launchAndLaterSweepsWaitForReadableHistory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RetainedAudioStore(directory: root.appendingPathComponent("audio"))
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let file = store.directory.appendingPathComponent(UUID().uuidString + ".wav")
        let wav = try PCM16WAV.encode(Data([1, 0]))
        try wav.write(to: file)
        let url = root.appendingPathComponent("history.json")
        let damaged = Data("{".utf8)
        try damaged.write(to: url)
        var history = TranscriptHistoryStore(fileURL: url)
        #expect(history.loadOutcome == .failed)
        for enabled in [true, false] {
            store.reconcileAtLaunch(history: &history, retentionEnabled: enabled)
            #expect(try Data(contentsOf: file) == wav)
        }
        history.remember("new", isPartial: false, delivery: .blockedFocus, engine: "test")
        store.sweep(history: &history)
        #expect(try Data(contentsOf: url) == damaged)
        #expect(try Data(contentsOf: file) == wav)
        try Data("[]".utf8).write(to: url)
        history = TranscriptHistoryStore(fileURL: url)
        #expect(history.loadOutcome == .empty)
        store.reconcileAtLaunch(history: &history, retentionEnabled: true)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func coldStartLinkedDirectoryHoldsSweepAndClearWithUnknownCounts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var history = TranscriptHistoryStore(fileURL: root.appendingPathComponent("history.json"))
        history.remember("fixture", isPartial: false, delivery: .reviewRequired, engine: "test")
        let record = try #require(history.entries.first)
        let directory = root.appendingPathComponent("audio")
        let writer = RetainedAudioStore(directory: directory)
        let pcm = Data([1, 0])
        writer.write(pcm: pcm, record: record, history: &history)
        let asset = try #require(history.entries.first?.audioAsset)
        let moved = root.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: directory, to: moved)
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: moved)
        let original = moved.appendingPathComponent(record.id.uuidString + ".wav")
        let wav = try Data(contentsOf: original)
        for clear in [false, true] {
            let store = RetainedAudioStore(directory: directory)
            #expect(!store.countsKnown)
            if clear { store.clear(history: &history) }
            else {
                let retryable = store.sweep(history: &history)
                #expect(retryable.contains(record.id))
            }
            #expect(!store.countsKnown)
            #expect(store.bytesUsed == 0 && store.fileCount == 0)
            #expect(history.entries.first?.audioAsset == (clear ? nil : asset))
            #expect(try Data(contentsOf: original) == wav)
        }
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.moveItem(at: moved, to: directory)
        let store = RetainedAudioStore(directory: directory)
        store.sweep(history: &history)
        #expect(store.countsKnown)
        #expect(store.bytesUsed == 0 && store.fileCount == 0)
        #expect(history.entries.first?.audioAsset == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(record.id.uuidString + ".wav").path))
    }

    @Test func coldStartSearchDeniedDirectoryKeepsReferencesAndCountsUnknown() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = root.appendingPathComponent("audio")
        defer {
            _ = chmod(directory.path, 0o700)
            try? FileManager.default.removeItem(at: root)
        }
        let historyURL = root.appendingPathComponent("history.json")
        var history = TranscriptHistoryStore(fileURL: historyURL)
        history.remember("fixture", isPartial: false, delivery: .reviewRequired, engine: "test")
        let record = try #require(history.entries.first)
        let writer = RetainedAudioStore(directory: directory)
        writer.write(pcm: Data([1, 0]), record: record, history: &history)
        let asset = try #require(history.entries.first?.audioAsset)
        let file = directory.appendingPathComponent(record.id.uuidString + ".wav")
        let wav = try Data(contentsOf: file)
        #expect(writer.countsKnown && writer.fileCount == 1 && writer.bytesUsed == wav.count)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: directory.path)
        let names: [String] = try {
            let fd = Darwin.open(directory.path, O_DIRECTORY | O_NOFOLLOW | O_RDONLY)
            try #require(fd >= 0)
            let opened = fdopendir(fd)
            if opened == nil { _ = Darwin.close(fd) }
            let stream = try #require(opened)
            defer { _ = closedir(stream) }
            var names: [String] = []
            while true {
                errno = 0
                let entry = readdir(stream)
                let readError = errno
                guard let entry else { try #require(readError == 0); break }
                if let name = withUnsafeBytes(of: &entry.pointee.d_name, {
                    String(validatingCString: $0.bindMemory(to: CChar.self).baseAddress!)
                }) { names.append(name) }
            }
            return names
        }()
        #expect(names.contains(file.lastPathComponent))
        var info = stat()
        let result = lstat(file.path, &info)
        let failure = errno
        try #require(result == -1 && failure == EACCES)

        for enabled in [true, false] {
            var loaded = TranscriptHistoryStore(fileURL: historyURL)
            let store = RetainedAudioStore(directory: directory)
            #expect(!store.countsKnown)
            store.reconcileAtLaunch(history: &loaded, retentionEnabled: enabled)
            // Zero-initialized numbers must not be presented as known empty.
            #expect(!store.countsKnown)
            #expect(store.fileCount == 0 && store.bytesUsed == 0)
            #expect(!store.sweepIsReusable)
            #expect(loaded.entries.first?.audioAsset == (enabled ? asset : nil))
            #expect(TranscriptHistoryStore(fileURL: historyURL).entries.first?.audioAsset == (enabled ? asset : nil))
        }
        writer.sweep(history: &history)
        #expect(!writer.countsKnown)
        #expect(writer.fileCount == 1 && writer.bytesUsed == wav.count)
        #expect(!writer.sweepIsReusable)
        #expect(history.entries.first?.audioAsset == asset)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        #expect(try Data(contentsOf: file) == wav)
        let recovered = RetainedAudioStore(directory: directory)
        recovered.sweep(history: &history)
        #expect(recovered.countsKnown)
        #expect(recovered.fileCount == 1 && recovered.bytesUsed == wav.count)
        #expect(history.entries.first?.audioAsset == asset)
    }

    @Test func missingDirectoryIsKnownEmptyAfterSweepOrClear() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var history = TranscriptHistoryStore(fileURL: root.appendingPathComponent("history.json"))
        for clear in [false, true] {
            let store = RetainedAudioStore(directory: root.appendingPathComponent("audio"))
            #expect(!store.countsKnown)
            if clear { store.clear(history: &history) }
            else { store.sweep(history: &history) }
            #expect(store.countsKnown)
            #expect(store.bytesUsed == 0 && store.fileCount == 0)
        }
    }


    @Test func replacedReplayPathAndLinkedRetentionDirectoryAreNotFollowed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var history = TranscriptHistoryStore(fileURL: root.appendingPathComponent("history.json"))
        _ = history.remember("fixture", isPartial: false, delivery: .reviewRequired, engine: "test")
        let record = try #require(history.entries.first)
        let directory = root.appendingPathComponent("audio")
        let store = RetainedAudioStore(directory: directory)
        store.write(pcm: Data([1, 0]), record: record, history: &history)
        let source = try store.prepareRead(record.id, history: &history)
        _ = try #require(history.entries.first?.audioAsset)
        let bytesUsed = store.bytesUsed
        let fileCount = store.fileCount
        let moved = root.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: directory, to: moved)
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: moved)
        #expect(throws: RetainedAudioStore.ReplayError.retryableRead) { try source.load() }
        store.clear(history: &history)
        #expect(history.entries.first?.audioAsset == nil)
        #expect(store.bytesUsed == bytesUsed && store.fileCount == fileCount)
        let original = moved.appendingPathComponent(source.file.lastPathComponent)
        #expect(try PCM16WAV.extractPCM(Data(contentsOf: original)) == Data([1, 0]))
        try FileManager.default.removeItem(at: directory)
        try Data([7]).write(to: directory)
        store.clear(history: &history)
        #expect(history.entries.first?.audioAsset == nil)
        #expect(store.bytesUsed == bytesUsed && store.fileCount == fileCount)
        #expect(try Data(contentsOf: directory) == Data([7]))
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: source.file, withDestinationURL: original)
        #expect(throws: RetainedAudioStore.ReplayError.retryableRead) { try source.load() }
    }

    @Test func hardLinkedReplayAndClearPreserveAssetAndBothNames() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var history = TranscriptHistoryStore(fileURL: root.appendingPathComponent("history.json"))
        history.remember("fixture", isPartial: false, delivery: .reviewRequired, engine: "test")
        let record = try #require(history.entries.first)
        let store = RetainedAudioStore(directory: root.appendingPathComponent("audio"))
        let pcm = Data([1, 0])
        store.write(pcm: pcm, record: record, history: &history)
        let source = try store.prepareRead(record.id, history: &history)
        let asset = try #require(history.entries.first?.audioAsset)
        let bytesUsed = store.bytesUsed
        let fileCount = store.fileCount
        let linked = root.appendingPathComponent("linked.wav")
        try FileManager.default.linkItem(at: source.file, to: linked)
        #expect(throws: RetainedAudioStore.ReplayError.retryableRead) { try source.load() }
        #expect(throws: RetainedAudioStore.ReplayError.retryableRead) { try store.read(record.id, history: &history) }
        let retryable = store.sweep(history: &history, now: asset.expiresAt.addingTimeInterval(1))
        #expect(retryable.contains(record.id))
        #expect(history.entries.first?.audioAsset == asset)
        store.clear(history: &history)
        #expect(history.entries.first?.audioAsset == nil)
        #expect(store.bytesUsed == bytesUsed && store.fileCount == fileCount)
        let wav = try PCM16WAV.encode(pcm)
        #expect(try Data(contentsOf: source.file) == wav)
        #expect(try Data(contentsOf: linked) == wav)
        try FileManager.default.removeItem(at: linked)
        store.clear(history: &history)
        #expect(history.entries.first?.audioAsset == nil)
        #expect(store.bytesUsed == 0 && store.fileCount == 0)
        #expect(!FileManager.default.fileExists(atPath: source.file.path))
    }

    @Test func clearDropsAllReferencesWhenOneWAVIsHardLinked() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var history = TranscriptHistoryStore(fileURL: root.appendingPathComponent("history.json"))
        let store = RetainedAudioStore(directory: root.appendingPathComponent("audio"))
        let pcm = Data([1, 0])
        let normalID = history.remember("normal", isPartial: false, delivery: .reviewRequired, engine: "test")
        let linkedID = history.remember("linked", isPartial: false, delivery: .reviewRequired, engine: "test")
        let normal = try #require(history.entries.first { $0.id == normalID })
        let linkedRecord = try #require(history.entries.first { $0.id == linkedID })
        store.write(pcm: pcm, record: normal, history: &history)
        store.write(pcm: pcm, record: linkedRecord, history: &history)
        let normalFile = store.directory.appendingPathComponent(normal.id.uuidString + ".wav")
        let linkedFile = store.directory.appendingPathComponent(linkedRecord.id.uuidString + ".wav")
        let linked = root.appendingPathComponent("linked.wav")
        try FileManager.default.linkItem(at: linkedFile, to: linked)
        store.clear(history: &history)
        let wav = try PCM16WAV.encode(pcm)
        #expect(history.entries.first { $0.id == normalID }?.audioAsset == nil)
        #expect(history.entries.first { $0.id == linkedID }?.audioAsset == nil)
        #expect(!FileManager.default.fileExists(atPath: normalFile.path))
        #expect(try Data(contentsOf: linkedFile) == wav)
        #expect(try Data(contentsOf: linked) == wav)
        try FileManager.default.removeItem(at: linked)
        store.clear(history: &history)
        #expect(throws: RetainedAudioStore.ReplayError.unavailable) {
            try store.prepareRead(linkedRecord.id, history: &history)
        }
        #expect(!FileManager.default.fileExists(atPath: linkedFile.path))
        #expect(history.entries.first { $0.id == linkedID }?.text == "linked")
    }

    @Test func retryableReplayAndExplicitDeletionScope() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("history.json")
        var history = TranscriptHistoryStore(fileURL: url)
        #expect(history.loadOutcome == .empty)
        let directory = root.appendingPathComponent("audio")
        let store = RetainedAudioStore(directory: directory, readData: { _ in throw CocoaError(.fileReadNoPermission) })
        history.remember("text", isPartial: false, delivery: .reviewRequired, engine: "test")
        let record = try #require(history.entries.first)
        store.write(pcm: Data([1, 0]), record: record, history: &history)
        let file = directory.appendingPathComponent(record.id.uuidString + ".wav")
        let original = try Data(contentsOf: file)
        #expect(throws: RetainedAudioStore.ReplayError.retryableRead) { try store.read(record.id, history: &history) }
        #expect(try Data(contentsOf: file) == original)
        #expect(history.entries.first?.audioAsset != nil)
        let statFailure = RetainedAudioStore(directory: directory, attributes: { _ in throw CocoaError(.fileReadUnknown) })
        #expect(throws: RetainedAudioStore.ReplayError.retryableRead) { try statFailure.read(record.id, history: &history) }
        #expect(try Data(contentsOf: file) == original)
        #expect(history.entries.first?.audioAsset != nil)
        #expect(TranscriptHistoryStore(fileURL: url).loadOutcome == .loaded)
        let other = directory.appendingPathComponent("keep.json")
        try Data([7]).write(to: other)
        store.clear(history: &history)
        #expect(try Data(contentsOf: other) == Data([7]))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(history.entries.first?.audioAsset == nil)
        #expect(history.entries.first?.audioUnavailableReason != nil)
        #expect(history.entries.first?.text == record.text)
    }

    @Test func privateFilesExpiryEvictionAndReconciliation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var history = TranscriptHistoryStore(fileURL: root.appendingPathComponent("history.json"))
        let store = RetainedAudioStore(directory: root.appendingPathComponent("audio"), capacity: 100)
        let now = Date()
        let pcm = Data([0, 1, 2, 3]) // 48 bytes with header; capacity holds two
        var ids: [UUID] = []
        for index in 0..<3 {
            let rememberedID = history.remember("text", isPartial: false, delivery: .automaticPasteDisabled,
                engine: "test", recordedAt: now.addingTimeInterval(Double(index) - 3))
            let id = try #require(rememberedID)
            ids.append(id)
            let record = try #require(history.entries.first { $0.id == id })
            store.write(pcm: pcm, record: record, history: &history)
        }
        #expect(store.fileCount == 2 && store.bytesUsed == 96)
        #expect(history.entries.first { $0.id == ids[0] }?.audioAsset == nil)
        let newest = store.directory.appendingPathComponent(ids[2].uuidString + ".wav")
        #expect(try PCM16WAV.extractPCM(Data(contentsOf: newest)) == pcm)
        let dirAttributes = try FileManager.default.attributesOfItem(atPath: store.directory.path)
        let fileAttributes = try FileManager.default.attributesOfItem(atPath: newest.path)
        #expect((dirAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        #expect((fileAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let orphan = store.directory.appendingPathComponent("orphan.wav")
        try pcm.write(to: orphan)
        try FileManager.default.removeItem(at: newest)
        store.sweep(history: &history, now: now)
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        #expect(history.entries.first { $0.id == ids[2] }?.audioAsset == nil)
        #expect(history.entries.first { $0.id == ids[2] }?.audioUnavailableReason != nil)
        store.sweep(history: &history, now: now.addingTimeInterval(7 * 86400))
        #expect(store.bytesUsed == 0 && store.fileCount == 0)
        #expect(history.entries.count == 3)
    }

    @Test func recordDeletionClearAndOversizeNeverLoseText() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var history = TranscriptHistoryStore(fileURL: root.appendingPathComponent("history.json"))
        let store = RetainedAudioStore(directory: root.appendingPathComponent("audio"))
        let rememberedID = history.remember("keep text", isPartial: false, delivery: .reviewRequired, engine: "test")
        let id = try #require(rememberedID)
        let record = try #require(history.entries.first)
        store.write(pcm: Data(count: 14_000_002), record: record, history: &history)
        #expect(history.entries.first?.audioAsset == nil && store.fileCount == 0)
        store.write(pcm: Data([1, 0]), record: record, history: &history)
        #expect(store.fileCount == 1)
        store.clear(history: &history)
        #expect(store.fileCount == 0 && history.entries.first?.text == "keep text")
        store.write(pcm: Data([1, 0]), record: record, history: &history)
        history.delete(id)
        store.sweep(history: &history)
        #expect(store.fileCount == 0)
        store.write(pcm: Data([1, 0]), record: record, history: &history)
        store.sweep(history: &history)
        #expect(store.fileCount == 0) // stale writer cannot leave an orphan
        let rememberedMeetingID = history.remember("meeting", isPartial: false,
            delivery: .automaticPasteDisabled, engine: "test", kind: "meeting")
        let meetingID = try #require(rememberedMeetingID)
        let meeting = try #require(history.entries.first { $0.id == meetingID })
        store.write(pcm: Data([1, 0]), record: meeting, history: &history)
        #expect(history.entries.first?.audioAsset == nil && store.fileCount == 0)
        let rememberedNextID = history.remember("next", isPartial: false,
            delivery: .automaticPasteDisabled, engine: "test")
        let nextID = try #require(rememberedNextID)
        let next = try #require(history.entries.first { $0.id == nextID })
        store.write(pcm: Data([1, 0]), record: next, history: &history)
        history.deleteAll()
        store.sweep(history: &history)
        #expect(store.fileCount == 0)
    }

    @Test func failedWriteKeepsHistoryAndCorruptReplayClearsReference() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var history = TranscriptHistoryStore(fileURL: root.appendingPathComponent("history.json"))
        let rememberedID = history.remember("keep", isPartial: false, delivery: .reviewRequired, engine: "test")
        let id = try #require(rememberedID)
        let record = try #require(history.entries.first)
        let blocked = root.appendingPathComponent("not-a-directory")
        try Data([0]).write(to: blocked)
        let failing = RetainedAudioStore(directory: blocked)
        failing.write(pcm: Data([1, 0]), record: record, history: &history)
        #expect(history.entries.first?.text == "keep" && history.entries.first?.audioAsset == nil)
        let store = RetainedAudioStore(directory: root.appendingPathComponent("audio"))
        store.write(pcm: Data([1, 0]), record: record, history: &history)
        try Data(count: 46).write(to: store.directory.appendingPathComponent(id.uuidString + ".wav"))
        #expect(throws: (any Error).self) { _ = try store.read(id, history: &history) }
        #expect(history.entries.first?.audioAsset == nil)
        #expect(!FileManager.default.fileExists(atPath: store.directory.appendingPathComponent(id.uuidString + ".wav").path))
        #expect(history.entries.first?.text == "keep")
        history.updateAudio(id, asset: .init(relativeFileName: id.uuidString + ".wav", pcmByteCount: Int.max,
            recordedAt: record.recordedAt, expiresAt: Date().addingTimeInterval(86400)))
        store.sweep(history: &history)
        #expect(history.entries.first?.audioAsset == nil) // corrupt metadata cannot overflow +44
    }

#if false
    @Test func clearedIDStaysUnreadableThroughStaleHistoryAfterAccessRestored() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = root.appendingPathComponent("audio")
        defer {
            _ = chmod(directory.path, 0o700)
            try? FileManager.default.removeItem(at: root)
        }
        let historyURL = root.appendingPathComponent("history.json")
        var history = TranscriptHistoryStore(fileURL: historyURL)
        history.remember("fixture", isPartial: false, delivery: .reviewRequired, engine: "test")
        let record = try #require(history.entries.first)
        let writer = RetainedAudioStore(directory: directory)
        writer.write(pcm: Data([1, 0]), record: record, history: &history)
        let asset = try #require(history.entries.first?.audioAsset)
        let file = directory.appendingPathComponent(record.id.uuidString + ".wav")
        let wav = try Data(contentsOf: file)
        // The write-time history copy keeps its reference; it is never reloaded.
        let stale = history
        #expect(stale.entries.first?.audioAsset == asset)

        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: directory.path)
        var loaded = TranscriptHistoryStore(fileURL: historyURL)
        let clearing = RetainedAudioStore(directory: directory)
        clearing.reconcileAtLaunch(history: &loaded, retentionEnabled: false)
        #expect(loaded.entries.first?.audioAsset == nil)
        #expect(TranscriptHistoryStore(fileURL: historyURL).entries.first?.audioAsset == nil)

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        #expect(try Data(contentsOf: file) == wav)
        // Contract 1: a cleared id must not become readable again through a
        // stale history copy once the surviving WAV is reachable, with no
        // intervening second clear.
        var staleCopy = stale
        let recovered = RetainedAudioStore(directory: directory)
        #expect(throws: RetainedAudioStore.ReplayError.unavailable) {
            try recovered.prepareRead(record.id, history: &staleCopy)
        }
        #expect(staleCopy.entries.first?.audioAsset == nil)
        #expect(staleCopy.entries.first?.text == "fixture")
    }

    @Test func clearedIDStaysUnreadableThroughStaleHistoryAfterHardLinkRemoved() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var history = TranscriptHistoryStore(fileURL: root.appendingPathComponent("history.json"))
        history.remember("fixture", isPartial: false, delivery: .reviewRequired, engine: "test")
        let record = try #require(history.entries.first)
        let store = RetainedAudioStore(directory: root.appendingPathComponent("audio"))
        store.write(pcm: Data([1, 0]), record: record, history: &history)
        let asset = try #require(history.entries.first?.audioAsset)
        let file = store.directory.appendingPathComponent(record.id.uuidString + ".wav")
        let stale = history
        #expect(stale.entries.first?.audioAsset == asset)
        let linked = root.appendingPathComponent("linked.wav")
        try FileManager.default.linkItem(at: file, to: linked)
        store.clear(history: &history)
        #expect(history.entries.first?.audioAsset == nil)
        #expect(FileManager.default.fileExists(atPath: file.path))
        try FileManager.default.removeItem(at: linked)
        // No second clear: the surviving WAV must stay unreadable even for a
        // history copy that still carries the reference.
        var staleCopy = stale
        #expect(throws: RetainedAudioStore.ReplayError.unavailable) {
            try store.prepareRead(record.id, history: &staleCopy)
        }
        #expect(staleCopy.entries.first?.audioAsset == nil)
        #expect(staleCopy.entries.first?.text == "fixture")
    }
#endif
    @Test func existingWiderDirectoryIsTightenedOnWrite() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("audio")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        var history = TranscriptHistoryStore(fileURL: root.appendingPathComponent("history.json"))
        let store = RetainedAudioStore(directory: directory)
        history.remember("text", isPartial: false, delivery: .reviewRequired, engine: "test")
        let record = try #require(history.entries.first)
        let pcm = Data([1, 0])
        store.write(pcm: pcm, record: record, history: &history)
        let file = directory.appendingPathComponent(record.id.uuidString + ".wav")
        #expect(history.entries.first?.audioAsset?.relativeFileName == file.lastPathComponent)
        #expect(try Data(contentsOf: file) == PCM16WAV.encode(pcm))
        let dirAttributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        #expect((dirAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        let fileAttributes = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect((fileAttributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(store.countsKnown && store.fileCount == 1 && store.bytesUsed == pcm.count + 44)
    }

    @Test func chmodRefusingDirectoryKeepsSweepAndReadWorking() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("audio")
        var history = TranscriptHistoryStore(fileURL: root.appendingPathComponent("history.json"))
        let writer = RetainedAudioStore(directory: directory)
        history.remember("text", isPartial: false, delivery: .reviewRequired, engine: "test")
        let record = try #require(history.entries.first)
        let pcm = Data([1, 0])
        writer.write(pcm: pcm, record: record, history: &history)
        let asset = try #require(history.entries.first?.audioAsset)
        let immutable = chflags(directory.path, UInt32(UF_IMMUTABLE)) == 0
        defer { _ = chflags(directory.path, 0) }
        try #require(immutable)
        let store = RetainedAudioStore(directory: directory)
        let retryable = store.sweep(history: &history)
        #expect(retryable.isEmpty)
        #expect(store.countsKnown && store.fileCount == 1 && store.bytesUsed == pcm.count + 44)
        #expect(history.entries.first?.audioAsset == asset)
        #expect(try store.read(record.id, history: &history) == pcm)
        #expect(history.entries.first?.audioAsset == asset)
    }
}
#endif
