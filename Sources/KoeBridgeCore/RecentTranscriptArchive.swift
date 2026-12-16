import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// An absolute path is walked from / once per operation. Do not normalize
/// through user-controlled links. The caller owns the returned descriptor.
package enum ArchiveDirectory {
    package static func descriptor(_ url: URL, create: Bool = false) throws -> Int32 {
        let path = url.path
        guard url.isFileURL, path.hasPrefix("/"), !path.utf8.contains(0) else { throw POSIXError(.EINVAL) }
        var parts = path.split(separator: "/").map(String.init)
        guard !parts.isEmpty, !parts.contains("."), !parts.contains("..") else { throw POSIXError(.EINVAL) }
        #if os(macOS)
        // System-provided spellings of temporary roots, not a general symlink resolver.
        if parts.first == "var" || parts.first == "tmp" { parts.insert("private", at: 0) }
        #endif
        let flags = O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_RDONLY
        var fd = open("/", flags)
        guard fd >= 0 else { throw failure() }
        do {
            for part in parts {
                var child = openat(fd, part, flags)
                if child < 0, errno == ENOENT, create {
                    guard mkdirat(fd, part, mode_t(0o700)) == 0 || errno == EEXIST else { throw failure() }
                    child = openat(fd, part, flags)
                }
                guard child >= 0 else { throw failure() }
                _ = close(fd)
                fd = child
            }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == geteuid() else { throw POSIXError(.EACCES) }
            if create, fchmod(fd, 0o700) != 0 { throw failure() }
            return fd
        } catch {
            _ = close(fd)
            throw error
        }
    }

    package static func failure() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

/// A recovery record. Credentials are never archived; optional audio lives in a separate private store.
public struct TranscriptRecord: Codable, Equatable, Identifiable, Sendable {
    public enum Delivery: String, Codable, Sendable {
        case pending
        case attemptedUnconfirmed
        case verifiedInserted
        case blockedFocus
        case missingPermission
        case insertionUnavailable
        case partiallyDirect
        case automaticPasteDisabled
        case recognitionInterrupted
        case reviewRequired
        case cancelledDelivery
        case interruptedDelivery

        public var label: String {
            switch self {
            case .pending: return "自動入力の処理待ち"
            case .attemptedUnconfirmed: return "自動入力を送信（受理は未確認）"
            case .verifiedInserted: return "自動入力の反映を確認"
            case .blockedFocus: return "安全確認のため未入力（入力先変更・システム中断等）"
            case .missingPermission: return "権限不足のため未入力"
            case .insertionUnavailable: return "直接入力イベントを送れませんでした"
            case .partiallyDirect: return "直接入力が途中で中断（履歴を確認）"
            case .automaticPasteDisabled: return "自動入力OFFのため保存のみ"
            case .recognitionInterrupted: return "認識失敗（途中結果を保存）"
            case .reviewRequired: return "認識内容を要確認（未入力）"
            case .cancelledDelivery: return "入力をキャンセルしました"
            case .interruptedDelivery: return "入力状況を要確認（処理が中断）"
            }
        }
    }

    public struct AudioAsset: Codable, Equatable, Sendable {
        public let relativeFileName: String
        public let pcmByteCount: Int
        public let recordedAt: Date
        public let expiresAt: Date
        public init(relativeFileName: String, pcmByteCount: Int, recordedAt: Date, expiresAt: Date) {
            self.relativeFileName = relativeFileName; self.pcmByteCount = pcmByteCount
            self.recordedAt = recordedAt; self.expiresAt = expiresAt
        }
    }
    public struct Retranscription: Codable, Equatable, Sendable {
        public let engine: String
        public let date: Date
        public let text: String
        public init(engine: String, date: Date = Date(), text: String) {
            self.engine = engine; self.date = date; self.text = text
        }
    }
    public var audioAsset: AudioAsset?
    public var audioUnavailableReason: String?
    public var retranscriptions: [Retranscription]
    public var kind: String?
    public let id: UUID
    public let recordedAt: Date
    public let engine: String
    public let text: String
    public let isPartial: Bool
    public var delivery: Delivery
    public var deliveryDetail: String?
    public let review: TranscriptReview?

    public init(id: UUID = UUID(), recordedAt: Date = Date(), engine: String,
                text: String, isPartial: Bool, delivery: Delivery, review: TranscriptReview? = nil,
                deliveryDetail: String? = nil, kind: String? = nil) {
        self.kind = kind
        self.retranscriptions = []
        self.id = id
        self.recordedAt = recordedAt
        self.engine = engine
        self.text = text
        self.isPartial = isPartial
        self.delivery = delivery
        self.review = review
        self.deliveryDetail = deliveryDetail
    }
    private enum CodingKeys: String, CodingKey {
        case id, recordedAt, engine, text, isPartial, delivery, deliveryDetail, review
        case audioAsset, audioUnavailableReason, retranscriptions, kind
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        recordedAt = try c.decode(Date.self, forKey: .recordedAt)
        engine = try c.decode(String.self, forKey: .engine)
        text = try c.decode(String.self, forKey: .text)
        isPartial = try c.decode(Bool.self, forKey: .isPartial)
        delivery = try c.decode(Delivery.self, forKey: .delivery)
        deliveryDetail = try c.decodeIfPresent(String.self, forKey: .deliveryDetail)
        review = try c.decodeIfPresent(TranscriptReview.self, forKey: .review)
        audioAsset = try c.decodeIfPresent(AudioAsset.self, forKey: .audioAsset)
        audioUnavailableReason = try c.decodeIfPresent(String.self, forKey: .audioUnavailableReason)
        retranscriptions = try c.decodeIfPresent([Retranscription].self, forKey: .retranscriptions) ?? []
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
    }

}

/// Stores only the newest textual results, bounded by maximumRecords; an unreadable old file is never overwritten.
/// The directory and JSON file are made private to the current macOS account.
public struct RecentTranscriptArchive {
    public static let maximumRecords = 500
    // Defensive bound for a corrupt or unexpectedly huge history file.
    public static let maximumFileBytes = 12 * 1024 * 1024
    public private(set) var entries: [TranscriptRecord]
    private let fileURL: URL

    public static var defaultFileURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("KoeBridge", isDirectory: true)
            .appendingPathComponent("recent-transcripts.json")
    }

    public init(fileURL: URL = RecentTranscriptArchive.defaultFileURL) throws {
        self.fileURL = fileURL
        entries = try Self.read(fileURL)
    }

    public mutating func insert(_ record: TranscriptRecord) throws {
        guard !record.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var updated = entries.filter { $0.id != record.id }
        updated.insert(record, at: 0)
        // Recognition completes out of order during continuous dictation.
        // History is ordered by recording time, not provider response timing.
        updated.sort { $0.recordedAt > $1.recordedAt }
        try saveUpdate(updated, retaining: record.id)
    }

    /// Fast path for a group of row edits. Near the byte limit, each edited
    /// row has its own eviction priority; let the caller replay individual edits.
    mutating func saveBatch(_ updated: [TranscriptRecord]) throws -> Bool {
        guard try encode(entries).count <= Self.maximumFileBytes else { return false }
        let data = try encode(updated)
        guard data.count <= Self.maximumFileBytes else { return false }
        try write(data)
        entries = updated
        return true
    }

    public mutating func updateDelivery(id: UUID, to delivery: TranscriptRecord.Delivery, detail: String? = nil) throws {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var updated = entries
        updated[index].delivery = delivery
        updated[index].deliveryDetail = detail
        // Delivery has already happened. A disk error must not leave the
        // running app showing "pending" and invite an accidental second input.
        try saveUpdate(updated, retaining: id)
    }

    public mutating func updateAudio(id: UUID, asset: TranscriptRecord.AudioAsset?, reason: String?) throws {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        var updated = entries
        updated[i].audioAsset = asset
        updated[i].audioUnavailableReason = reason
        try saveUpdate(updated, retaining: id)
    }

    public mutating func appendRetranscription(id: UUID, result: TranscriptRecord.Retranscription) throws {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        var updated = entries
        updated[i].retranscriptions.append(result)
        try saveUpdate(updated, retaining: id)
    }

    public mutating func delete(id: UUID) throws {
        let updated = entries.filter { $0.id != id }
        try write(encode(updated))
        entries = updated
    }

    public mutating func deleteAll() throws {
        try write(encode([]))
        entries = []
    }

    public enum ArchiveError: Error, LocalizedError {
        case tooLarge
        public var errorDescription: String? { "履歴のサイズが安全上限を超えています。既存ファイルは保持しました" }
    }

    private func encode(_ contents: [TranscriptRecord]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(contents)
    }

    private mutating func saveUpdate(_ proposed: [TranscriptRecord], retaining id: UUID) throws {
        var candidate = Array(proposed.prefix(Self.maximumRecords))
        guard candidate.contains(where: { $0.id == id }) else { throw ArchiveError.tooLarge }
        var data = try encode(candidate)
        if data.count > Self.maximumFileBytes {
            // Preserve the edited row, evicting the oldest other rows first.
            // Measure actual JSON bytes, including escaped strings and formatting.
            guard let index = candidate.firstIndex(where: { $0.id == id }) else { throw ArchiveError.tooLarge }
            let changed = candidate.remove(at: index)
            func keeping(_ others: Int) -> [TranscriptRecord] {
                var result = Array(candidate.prefix(others))
                result.insert(changed, at: min(index, result.count))
                return result
            }
            var low = 0
            var high = candidate.count
            while low < high {
                let mid = (low + high + 1) / 2
                if try encode(keeping(mid)).count <= Self.maximumFileBytes {
                    low = mid
                } else { high = mid - 1 }
            }
            candidate = keeping(low)
            data = try encode(candidate)
            guard data.count <= Self.maximumFileBytes else { throw ArchiveError.tooLarge }
        }
        // Size rejection leaves the old working set intact. Only size-checked
        // changes are eligible for a later retry after a filesystem error.
        entries = candidate
        try write(data)
    }

    // One application owns this archive. Serialize cleanup with publication
    // across in-process instances; this does not merge concurrent snapshots.
    private static let publication = NSLock()

    private static func leaf(_ url: URL) throws -> String {
        let name = url.lastPathComponent
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              !name.utf8.contains(0) else { throw POSIXError(.EINVAL) }
        return name
    }

    private static func existingFile(_ dir: Int32, _ name: String) throws -> Bool {
        var info = stat()
        guard fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return false }
            throw ArchiveDirectory.failure()
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == geteuid() else { throw POSIXError(.EACCES) }
        return true
    }

    // Only the final JSON is authoritative. A crash may leave an unpublished
    // stage in the private directory; never promote it over a committed file.
    private static func discardStage(_ dir: Int32, _ name: String) throws {
        if try existingFile(dir, name), unlinkat(dir, name, 0) != 0 { throw ArchiveDirectory.failure() }
    }

    private static func read(_ url: URL) throws -> [TranscriptRecord] {
        publication.lock()
        defer { publication.unlock() }
        let name = try leaf(url)
        let dir: Int32
        do {
            dir = try ArchiveDirectory.descriptor(url.deletingLastPathComponent())
        } catch let error as POSIXError where error.code == .ENOENT {
            return []
        }
        defer { _ = close(dir) }
        let stage = "." + name + ".koebridge-partial"
        guard try existingFile(dir, name) else {
            try? discardStage(dir, stage)
            return []
        }
        let fd = openat(dir, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw ArchiveDirectory.failure() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == geteuid() else { throw POSIXError(.EACCES) }
        guard info.st_size <= maximumFileBytes else { throw ArchiveError.tooLarge }
        var data = Data()
        while let part = try file.read(upToCount: min(65536, maximumFileBytes + 1 - data.count)), !part.isEmpty {
            data.append(part)
            guard data.count <= maximumFileBytes else { throw ArchiveError.tooLarge }
        }
        guard data.count == info.st_size else { throw POSIXError(.EIO) }
        let rows = try JSONDecoder().decode([TranscriptRecord].self, from: data)
        try? discardStage(dir, stage)
        return Array(rows.prefix(maximumRecords))
    }

    private func write(_ data: Data) throws {
        guard data.count <= Self.maximumFileBytes else { throw ArchiveError.tooLarge }
        Self.publication.lock()
        defer { Self.publication.unlock() }
        let name = try Self.leaf(fileURL)
        let dir = try ArchiveDirectory.descriptor(fileURL.deletingLastPathComponent(), create: true)
        defer { _ = close(dir) }
        _ = try Self.existingFile(dir, name)
        let stage = "." + name + ".koebridge-partial"
        try Self.discardStage(dir, stage)
        let fd = openat(dir, stage, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else { throw ArchiveDirectory.failure() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var published = false
        defer { if !published { _ = unlinkat(dir, stage, 0) } }
        guard fchmod(fd, 0o600) == 0 else { throw ArchiveDirectory.failure() }
        try file.write(contentsOf: data)
        try file.synchronize()
        try file.close()
        guard renameat(dir, stage, dir, name) == 0 else { throw ArchiveDirectory.failure() }
        published = true
    }
}
