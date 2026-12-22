#if os(macOS)
import Foundation

extension RecordingStore {
    func children(_ url: URL) throws -> [URL] {
        try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil).map {
            guard try $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw RecordFailure.invalid }
            return $0
        }
    }
    func catalog() throws -> [RecordSession] {
        guard fm.fileExists(atPath: sessions.path) else { return [] }
        return try children(sessions).map { url -> RecordSession in
            let s: RecordSession = try read(url.appendingPathComponent("session.json"))
            guard s.id == url.lastPathComponent, RecordTime.iso.date(from: s.start.wall_iso) != nil else { throw RecordFailure.invalid }
            return s
        }.sorted { $0.start.wall_iso < $1.start.wall_iso }
    }
    func protect(_ id: String, _ value: Bool) throws {
        let file = try folder(id).appendingPathComponent("session.json")
        var s: RecordSession = try read(file)
        s.protected = value
        try write(JSONEncoder().encode(s), file)
    }
    func delete(_ id: String, number: Int? = nil) throws {
        let keys: [RecordKey] = try rows(indexURL)
        let url = try number.map { try take(.init(session: id, take: $0)) } ?? folder(id)
        try fm.removeItem(at: url)
        try write(lines(keys.filter { $0.session != id || (number != nil && $0.take != number) }), indexURL)
    }
    func deleteAll() throws {
        if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) }
    }
    func size(_ url: URL) throws -> Int {
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if info.isDirectory == true { return try children(url).reduce(0) { try $0 + size($1) } }
        guard let bytes = info.fileSize else { throw RecordFailure.storage }
        return bytes
    }
    func prune(now: Date = Date(), limit: Int = 20_000_000_000) throws {
        let all = try catalog()
        guard !all.isEmpty else { return }
        var bytes = try size(root)
        for s in all where !s.protected {
            guard let start = RecordTime.iso.date(from: s.start.wall_iso) else { throw RecordFailure.invalid }
            if bytes > limit || now.timeIntervalSince(start) >= 90 * 86400 {
                let removed = try size(folder(s.id)) + size(indexURL)
                try delete(s.id)
                bytes += try size(indexURL) - removed
            }
        }
    }
}
#endif
