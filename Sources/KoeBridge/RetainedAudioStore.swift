#if os(macOS)
import Foundation
import Darwin
import KoeBridgeCore

/// Main-actor owner; commits and consent changes are synchronous, so an old
/// take cannot restore audio after deletion/opt-out. Text survives every error.
@MainActor final class RetainedAudioStore {
    static let maximumBytes = 250_000_000
    static let lifetime: TimeInterval = 7 * 24 * 60 * 60
    let directory: URL
    private let attributes: (URL) throws -> [FileAttributeKey: Any]
    private let readData: @Sendable (URL) throws -> Data
    private let capacity: Int
    // Valid only for the caller's current synchronous reconciliation. Keep the
    // original retry path for holds, repairs, unknown stats and capacity evictions.
    private var validatedIDs = Set<UUID>()
    private var validUntil = Date.distantPast
    var sweepIsReusable: Bool { Date() < validUntil }

    private(set) var bytesUsed = 0
    private(set) var fileCount = 0
    private(set) var countsKnown = false

    init(directory: URL = RecentTranscriptArchive.defaultFileURL.deletingLastPathComponent()
        .appendingPathComponent("RetainedAudio", isDirectory: true), capacity: Int = 250_000_000,
        attributes: @escaping (URL) throws -> [FileAttributeKey: Any] = { try RetainedAudioStore.fileAttributes($0) },
        readData: @escaping @Sendable (URL) throws -> Data = { try RetainedAudioStore.readWAV($0) }) {
        self.attributes = attributes
        self.readData = readData
        self.directory = directory; self.capacity = capacity
    }

    private nonisolated static func withDirectory<T>(_ url: URL, create: Bool = false,
                                                      _ body: (Int32) throws -> T) throws -> T {
        let dir = try ArchiveDirectory.descriptor(url, create: create)
        defer { Darwin.close(dir) }
        return try body(dir)
    }

    private nonisolated static func fileAttributes(_ url: URL) throws -> [FileAttributeKey: Any] {
        do {
            return try withDirectory(url.deletingLastPathComponent()) { dir in
                var info = stat()
                guard fstatat(dir, url.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                    throw ArchiveDirectory.failure()
                }
                guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(), info.st_nlink == 1 else {
                    throw POSIXError(.EACCES)
                }
                return [.type: FileAttributeType.typeRegular, .size: NSNumber(value: info.st_size),
                        .referenceCount: NSNumber(value: info.st_nlink)]
            }
        } catch let error as POSIXError where error.code == .ENOENT {
            throw CocoaError(.fileReadNoSuchFile)
        }
    }

    private nonisolated static func readWAV(_ url: URL) throws -> Data {
        try withDirectory(url.deletingLastPathComponent()) { dir in
            let fd = openat(dir, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw ReplayError.retryableRead }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat()
            let limit = GeminiRecheckWire.maximumPCMBytes + 44
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  info.st_uid == geteuid(), info.st_size >= 44, info.st_size <= limit else { throw ReplayError.retryableRead }
            var data = Data()
            while let part = try handle.read(upToCount: min(64 * 1024, limit + 1 - data.count)), !part.isEmpty {
                data.append(part)
                guard data.count <= limit else { throw ReplayError.retryableRead }
            }
            return data
        }
    }

    private func writeWAV(_ wav: Data, to file: URL) throws {
        try Self.withDirectory(directory, create: true) { dir in
            // A record owns one immutable file. Do not replace an earlier
            // committed WAV while the history still refers to its old bytes.
            var prior = stat()
            guard fstatat(dir, file.lastPathComponent, &prior, AT_SYMLINK_NOFOLLOW) < 0, errno == ENOENT else {
                throw CocoaError(.fileWriteFileExists)
            }
            // The normal sweep also removes staging files left by an interrupted write.
            let name = ".retained-" + UUID().uuidString + ".wav"
            let fd = openat(dir, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
            guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
            defer { _ = unlinkat(dir, name, 0) }
            let staged = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            guard fchmod(fd, 0o600) == 0 else { throw CocoaError(.fileWriteNoPermission) }
            try staged.write(contentsOf: wav)
            try staged.synchronize()
            try staged.close()
            guard renameat(dir, name, dir, file.lastPathComponent) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    private func url(for record: TranscriptRecord) -> URL {
        directory.appendingPathComponent(record.id.uuidString + ".wav")
    }

    private var clearedLedgerName: String {
        directory.lastPathComponent + ".cleared.json"
    }

    private var clearedLedgerParent: URL {
        directory.deletingLastPathComponent()
    }

    private func loadClearedIDs() -> Set<UUID>? {
        do {
            return try Self.withDirectory(clearedLedgerParent) { parent in
                let fd = openat(parent, clearedLedgerName, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else {
                    if errno == ENOENT { return [] }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? handle.close() }
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                      info.st_uid == geteuid(), info.st_nlink == 1 else {
                    throw POSIXError(.EACCES)
                }
                let data = try handle.readToEnd() ?? Data()
                let names = try JSONDecoder().decode([String].self, from: data)
                var ids = Set<UUID>()
                for name in names {
                    guard let id = UUID(uuidString: name), id.uuidString == name else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    ids.insert(id)
                }
                return ids
            }
        } catch let error as POSIXError where error.code == .ENOENT {
            // The ledger parent does not exist yet: there is no ledger, and
            // no WAV can survive under a missing parent. Empty ledger.
            return []
        } catch {
            return nil
        }
    }

    @discardableResult
    private func persistClearedIDs(_ ids: Set<UUID>) -> Bool {
        do {
            try Self.withDirectory(clearedLedgerParent) { parent in
                var prior = stat()
                if fstatat(parent, clearedLedgerName, &prior, AT_SYMLINK_NOFOLLOW) == 0 {
                    guard prior.st_mode & S_IFMT == S_IFREG, prior.st_uid == geteuid(),
                          prior.st_nlink == 1 else {
                        throw POSIXError(.EACCES)
                    }
                    if ids.isEmpty {
                        guard unlinkat(parent, clearedLedgerName, 0) == 0 || errno == ENOENT else {
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                        return
                    }
                } else {
                    guard errno == ENOENT else {
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    if ids.isEmpty { return }
                }
                let names = ids.map(\.uuidString).sorted()
                let data = try JSONEncoder().encode(names)
                let temporary = ".retained-cleared-" + UUID().uuidString + ".json"
                let fd = openat(parent, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                                mode_t(0o600))
                guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                defer { _ = unlinkat(parent, temporary, 0) }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                guard fchmod(fd, 0o600) == 0 else { throw POSIXError(.EACCES) }
                try handle.write(contentsOf: data)
                try handle.synchronize()
                try handle.close()
                guard renameat(parent, temporary, parent, clearedLedgerName) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
            return true
        } catch {
            return false
        }
    }

    private func pruneClearedIDs(_ ids: Set<UUID>) -> Set<UUID> {
        do {
            return try Self.withDirectory(directory) { dir in
                var retained = ids
                for id in ids {
                    var info = stat()
                    if fstatat(dir, id.uuidString + ".wav", &info, AT_SYMLINK_NOFOLLOW) < 0, errno == ENOENT {
                        retained.remove(id)
                    }
                }
                return retained
            }
        } catch let error as POSIXError where error.code == .ENOENT {
            return []
        } catch {
            return ids
        }
    }

    private func clearClearedID(_ id: UUID) {
        guard var ids = loadClearedIDs(), ids.remove(id) != nil else { return }
        _ = persistClearedIDs(ids)
    }

    @discardableResult
    func write(pcm: Data, record: TranscriptRecord, history: inout TranscriptHistoryStore,
               followingSweep: Bool = false) -> Bool {
        guard history.isSaved(record.id), record.kind == nil,
              let row = history.entries.first(where: { $0.id == record.id }),
              row.kind == nil, row.recordedAt == record.recordedAt,
              !history.referencedAudioIDs.contains(record.id),
              !pcm.isEmpty, pcm.count <= GeminiRecheckWire.maximumPCMBytes else { return followingSweep && sweepIsReusable }
        var observedAttributes: Result<[FileAttributeKey: Any], Error>?
        do {
            let file = url(for: record)
            try writeWAV(PCM16WAV.encode(pcm), to: file)
            clearClearedID(record.id)
            history.updateAudio(record.id, asset: .init(relativeFileName: file.lastPathComponent,
                pcmByteCount: pcm.count, recordedAt: record.recordedAt,
                expiresAt: record.recordedAt.addingTimeInterval(Self.lifetime)))
            let expiry = record.recordedAt.addingTimeInterval(Self.lifetime)
            if followingSweep, sweepIsReusable, history.isSaved(record.id),
               !validatedIDs.contains(record.id), expiry > Date(),
               history.referencedAudioIDs == validatedIDs.union([record.id]),
               pcm.count + 44 <= capacity - bytesUsed {
                let observed = Result { try attributes(file) }
                observedAttributes = observed
                if case let .success(attrs) = observed,
                   attrs[.type] as? FileAttributeType == .typeRegular,
                   (attrs[.referenceCount] as? NSNumber)?.intValue == 1,
                   let size = (attrs[.size] as? NSNumber)?.intValue, size == pcm.count + 44 {
                    validatedIDs.insert(record.id)
                    fileCount += 1
                    bytesUsed += size
                    validUntil = min(validUntil, expiry)
                    return true
                }
            }
        } catch {
            DiagnosticLog.record("retained audio write failed")
        }
        sweep(history: &history, observedID: record.id, observedAttributes: observedAttributes)
        return sweepIsReusable
    }

    func reconcileAtLaunch(history: inout TranscriptHistoryStore, retentionEnabled: Bool) {
        guard canSweep(history) else { return }
        if retentionEnabled { sweep(history: &history) } else { clear(history: &history) }
    }

    private func canSweep(_ history: TranscriptHistoryStore) -> Bool {
        guard history.loadOutcome != .failed else {
            countsKnown = false
            validUntil = .distantPast
            DiagnosticLog.record("retained_audio_sweep_held reason=history_load_failed")
            return false
        }
        return true
    }

    private func wavFiles() throws -> [URL] {
        let fd = try ArchiveDirectory.descriptor(directory)
        guard let stream = fdopendir(fd) else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            Darwin.close(fd)
            throw error
        }
        defer { closedir(stream) }
        var files: [URL] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                guard errno == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                break
            }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(validatingCString: $0.bindMemory(to: CChar.self).baseAddress!)
            }
            guard let name else { throw POSIXError(.EILSEQ) }
            if (name as NSString).pathExtension.lowercased() == "wav" {
                files.append(directory.appendingPathComponent(name))
            }
        }
        return files
    }

    /// Called at launch, after writes, after archive mutations, and before replay.
    /// Canonical UUID paths only: archive metadata never controls a filesystem path.
    @discardableResult
    func sweep(history: inout TranscriptHistoryStore, now: Date = Date(), observedID: UUID? = nil,
               observedAttributes: Result<[FileAttributeKey: Any], Error>? = nil) -> Set<UUID> {
        validUntil = .distantPast
        guard canSweep(history) else { return [] }
        guard var clearedIDs = loadClearedIDs() else {
            countsKnown = false
            validUntil = .distantPast
            DiagnosticLog.record("retained_audio_sweep_held reason=cleared_ledger_unreadable")
            return history.referencedAudioIDs
        }
        var retryable: Set<UUID> = []
        let records = history.entries
        let files: [URL]
        do { files = try wavFiles() }
        catch let error as POSIXError where error.code == .ENOENT { files = [] }
        catch {
            countsKnown = false
            DiagnosticLog.record("retained_audio_sweep_held reason=directory_unavailable")
            return history.referencedAudioIDs
        }
        let pruned = pruneClearedIDs(clearedIDs)
        if pruned != clearedIDs {
            _ = persistClearedIDs(pruned)
            clearedIDs = pruned
        }
        let liveNames = Set(history.referencedAudioIDs.subtracting(clearedIDs).map { $0.uuidString + ".wav" })
        // The spelling returned by the filesystem is significant, including
        // on case-insensitive volumes. Do not treat a live alias as an orphan.
        let folded = Set(liveNames.map { $0.lowercased() })
        let aliases = files.contains {
            !liveNames.contains($0.lastPathComponent) && folded.contains($0.lastPathComponent.lowercased())
        }
        guard !aliases else {
            countsKnown = false
            return history.referencedAudioIDs
        }
        for file in files where !liveNames.contains(file.lastPathComponent) { remove(file) }
        var live: [(TranscriptRecord, Int)] = []
        for record in records {
            guard let asset = record.audioAsset else { continue }
            guard record.kind == nil else {
                retryable.insert(record.id)
                continue
            }
            let file = url(for: record)
            if clearedIDs.contains(record.id) {
                do {
                    _ = try Self.fileAttributes(file)
                } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                    history.updateAudio(record.id, asset: nil, reason: "保存音声を削除しました")
                    continue
                } catch {
                    // Removal below retains the reference if this is not safely removable.
                }
                if remove(file) {
                    history.updateAudio(record.id, asset: nil, reason: "保存音声を削除しました")
                } else {
                    retryable.insert(record.id)
                }
                continue
            }
            let attrs: [FileAttributeKey: Any]
            do {
                if record.id == observedID, let observedAttributes { attrs = try observedAttributes.get() }
                else { attrs = try attributes(file) }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                history.updateAudio(record.id, asset: nil, reason: "保存音声が見つかりません")
                continue
            } catch {
                retryable.insert(record.id)
                DiagnosticLog.record("retained_audio_stat_retryable")
                continue
            }
            guard (attrs[.referenceCount] as? NSNumber)?.intValue == 1 else {
                retryable.insert(record.id)
                continue
            }
            guard let size = (attrs[.size] as? NSNumber)?.intValue, let type = attrs[.type] as? FileAttributeType else {
                retryable.insert(record.id)
                continue
            }
            let reason: String?
            if asset.expiresAt <= now || record.recordedAt.addingTimeInterval(Self.lifetime) <= now {
                reason = "保存期間（7日）を過ぎたため音声を削除しました"
            } else if asset.pcmByteCount <= 0 || asset.pcmByteCount > GeminiRecheckWire.maximumPCMBytes
                        || !asset.pcmByteCount.isMultiple(of: 2)
                        || asset.relativeFileName != file.lastPathComponent || size != asset.pcmByteCount + 44
                        || type != .typeRegular {
                reason = "保存音声が見つからないか破損しています"
            } else { reason = nil }
            if let reason {
                if remove(file) { history.updateAudio(record.id, asset: nil, reason: reason) }
                else { retryable.insert(record.id) }
            } else { live.append((record, size)) }
        }
        var total = live.reduce(0) { $0 + $1.1 }
        let oldestFirst = live.sorted(by: { $0.0.recordedAt < $1.0.recordedAt })
        var index = 0
        while total > capacity && index < oldestFirst.count {
            let (record, size) = oldestFirst[index]
            if remove(url(for: record)) {
                total -= size
                history.updateAudio(record.id, asset: nil, reason: "保存容量（250 MB）の上限により音声を削除しました")
            } else { retryable.insert(record.id) }
            index += 1
        }
        refreshCounts(files)
        if !retryable.isEmpty { countsKnown = false }
        if countsKnown, retryable.isEmpty, index == 0, live.count == files.count, live.count == liveNames.count,
           fileCount == live.count, bytesUsed == total {
            validatedIDs = Set(live.map { $0.0.id })
            validUntil = live.reduce(.distantFuture) { limit, item in
                min(limit, item.0.audioAsset!.expiresAt, item.0.recordedAt.addingTimeInterval(Self.lifetime))
            }
        }
        return retryable
    }

    private func refreshCounts(_ listing: [URL]) {
        // Count real files, not references. Keep old values but mark them
        // unknown on a failed measurement. Never follow a parent by URL.
        var count = 0
        var bytes = 0
        for file in listing {
            do {
                let attrs = try Self.fileAttributes(file)
                guard let size = (attrs[.size] as? NSNumber)?.intValue,
                      size >= 0, size <= Int.max - bytes else { countsKnown = false; return }
                count += 1
                bytes += size
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                continue
            } catch {
                countsKnown = false
                return
            }
        }
        fileCount = count
        bytesUsed = bytes
        countsKnown = true
    }

    func clear(history: inout TranscriptHistoryStore) {
        validUntil = .distantPast
        validatedIDs.removeAll()
        var targets = history.referencedAudioIDs
        do {
            targets.formUnion(try wavFiles().compactMap { file in
                let name = file.lastPathComponent
                guard name.hasSuffix(".wav") else { return nil }
                return UUID(uuidString: String(name.dropLast(4)))
            })
        } catch {
            // The reference-derived portion remains sufficient when enumeration is unavailable.
        }
        var ledgerFailed = false
        if !targets.isEmpty {
            if let existing = loadClearedIDs() {
                if !persistClearedIDs(existing.union(targets)) {
                    ledgerFailed = true
                    DiagnosticLog.record("retained audio cleared ledger failed")
                }
            } else {
                ledgerFailed = true
                DiagnosticLog.record("retained audio cleared ledger failed")
            }
        }
        history.clearAudioReferences(reason: "保存音声を削除しました")
        let referenceSaveFailed = !history.problem.isEmpty
        let files: [URL]
        do { files = try wavFiles() }
        catch let error as POSIXError where error.code == .ENOENT { files = [] }
        catch { countsKnown = false; return }
        for file in files { _ = remove(file) }
        refreshCounts(files)
        if referenceSaveFailed || ledgerFailed { countsKnown = false }
    }

    struct ReplaySource: Sendable {
        let id: UUID
        let asset: TranscriptRecord.AudioAsset
        let file: URL
        let readData: @Sendable (URL) throws -> Data

        nonisolated func load() throws -> Data {
            let data: Data
            do { data = try readData(file) } catch { throw ReplayError.retryableRead }
            let pcm = try PCM16WAV.extractPCM(data)
            guard pcm.count == asset.pcmByteCount else { throw ReplayError.unavailable }
            return pcm
        }

        nonisolated func loadOnWorker() async throws -> Data { try load() }
    }

    func prepareRead(_ id: UUID, history: inout TranscriptHistoryStore) throws -> ReplaySource {
        let retryable = sweep(history: &history)
        guard !retryable.contains(id) else { throw ReplayError.retryableRead }
        guard let record = history.entries.first(where: { $0.id == id }), let asset = record.audioAsset else {
            throw ReplayError.unavailable
        }
        return ReplaySource(id: id, asset: asset, file: url(for: record), readData: readData)
    }

    func handleReadFailure(_ error: Error, source: ReplaySource, history: inout TranscriptHistoryStore) {
        if case ReplayError.retryableRead = error { return }
        guard history.entries.first(where: { $0.id == source.id })?.audioAsset == source.asset else { return }
        guard remove(source.file) else { return }
        history.updateAudio(source.id, asset: nil, reason: "保存音声が見つからないか破損しています")
    }

    func read(_ id: UUID, history: inout TranscriptHistoryStore) throws -> Data {
        let source = try prepareRead(id, history: &history)
        do { return try source.load() }
        catch { handleReadFailure(error, source: source, history: &history); throw error }
    }

    @discardableResult
    private func remove(_ url: URL) -> Bool {
        do {
            return try Self.withDirectory(directory) { dir in
                var info = stat()
                let name = url.lastPathComponent
                guard fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                    if errno == ENOENT { return true }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_uid == geteuid() else {
                    throw CocoaError(.fileWriteUnknown)
                }
                if unlinkat(dir, name, 0) != 0 && errno != ENOENT { throw CocoaError(.fileWriteUnknown) }
                return true
            }
        }
        catch let error as POSIXError where error.code == .ENOENT { return true }
        catch {
            DiagnosticLog.record("retained audio deletion failed")
            return false
        }
    }
    enum ReplayError: Error, LocalizedError {
        case unavailable, localLimit, retryableRead
        var errorDescription: String? {
            switch self {
            case .retryableRead: return "保存音声を読み込めません。時間をおいて再試行してください"
            case .unavailable: return "保存音声がありません（期限切れ・削除・未保存）"
            case .localLimit: return "Appleの再文字起こしは50秒以内の保存音声に限ります"
            }
        }
    }
}
#endif
