#if os(macOS)
import Foundation
import Darwin
import KoeBridgeCore

struct RecordTime: Codable, Equatable {
    let mono_ns: Int64
    let wall_iso: String
}
struct RecordFrame: Codable, Equatable {
    let frame: Int
    let mono_ns: Int64
    let wall_iso: String
    let dropped: Bool
}
struct RecordConsent: Codable, Equatable {
    let id: UUID
    let accepted: RecordTime
    let version: String
}
struct RecordDevices: Codable, Equatable {
    let camera, cameraID, microphone: String
}
struct RecordSession: Codable, Equatable, Identifiable {
    let uuid: UUID
    let start: RecordTime
    let devices: RecordDevices
    let consent: RecordConsent
    var protected = false
    var mode = "session"
    var id: String { start.wall_iso.replacingOccurrences(of: ":", with: "-") + "-" + uuid.uuidString }
}
struct RecordASR: Codable, Equatable {
    let start, end: RecordTime
    let final: String?
    let partials: [String]
    let errorKind: String?
    var engine = "apple_ondevice"
}
struct RecordCadence: Codable, Equatable {
    let medianNS, p95NS, maxNS: Double?
    let gaps: Int
    let missingNS: Double
    let failures: [String]
    let passed: Bool
}
struct RecordKey: Codable, Hashable {
    let session: String
    let take: Int
}
struct RecordManifest: Codable, Equatable {
    let key: RecordKey
    let start, audioStart, audioEnd: RecordTime
    let devices: RecordDevices
    let consentID: UUID
    let label: String?
    let cadence: RecordCadence
    let frameCount: Int
    let version, build: String
    var engine = "apple_ondevice"
    var language = "ja-JP"
    var mode = "session"
}
enum RecordFailure: Error { case invalid, capture, storage }

struct RecordingStore {
    let root: URL
    let fm = FileManager.default
    static var local: Self {
        Self(root: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KoeBridge/RecordingMode"))
    }
    var sessions: URL { root.appendingPathComponent("sessions") }
    var indexURL: URL { root.appendingPathComponent("index.jsonl") }

    // Check each existing prefix before creating anything. Resolving just the
    // final URL misses redirects when the last component does not exist yet.
    func validateDirectory(_ url: URL) throws {
        var path = ""
        for component in url.path.split(separator: "/") {
            guard component != ".", component != ".." else { throw RecordFailure.storage }
            path += "/" + String(component)
            var info = stat()
            guard lstat(path, &info) == 0 else {
                if errno == ENOENT { continue }
                throw RecordFailure.storage
            }
            // macOS temporary directories may use these system aliases.
            if (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR) { continue }
            guard path == "/var" || path == "/tmp" else { throw RecordFailure.storage }
            let target = try fm.destinationOfSymbolicLink(atPath: path)
            guard target == "private" + path || target == "/private" + path else { throw RecordFailure.storage }
            path = "/private" + path
            try validateDirectory(URL(fileURLWithPath: path, isDirectory: true))
        }
    }
    func directory(_ url: URL) throws {
        try validateDirectory(url)
        try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try validateDirectory(url)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
    func write(_ data: Data, _ url: URL) throws {
        try validateDirectory(url.deletingLastPathComponent())
        let temp = url.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString)
        guard fm.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw RecordFailure.storage }
        defer { try? fm.removeItem(at: temp) }
        try data.write(to: temp)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
        guard rename(temp.path, url.path) == 0 else { throw RecordFailure.storage }
    }
    func lines<T: Encodable>(_ rows: [T]) throws -> Data {
        var data = Data()
        for row in rows { data.append(try JSONEncoder().encode(row)); data.append(10) }
        return data
    }
    func read<T: Decodable>(_ url: URL) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    }
    func rows<T: Decodable>(_ url: URL) throws -> [T] {
        try Data(contentsOf: url).split(separator: UInt8(10)).map { try JSONDecoder().decode(T.self, from: Data($0)) }
    }
    func folder(_ id: String) throws -> URL {
        guard !id.isEmpty, !id.contains("/"), !id.contains("\0"), id != ".", id != ".." else { throw RecordFailure.invalid }
        let url = sessions.appendingPathComponent(id)
        try validateDirectory(url)
        return url
    }
    func take(_ key: RecordKey) throws -> URL {
        let url = try folder(key.session).appendingPathComponent("takes/\(key.take)")
        try validateDirectory(url)
        return url
    }
    func create(_ session: RecordSession) throws {
        try directory(root)
        try directory(sessions)
        let url = try folder(session.id)
        guard !fm.fileExists(atPath: url.path) else { throw RecordFailure.invalid }
        try directory(url)
        do {
            try directory(url.appendingPathComponent("takes"))
            try write(JSONEncoder().encode(session), url.appendingPathComponent("session.json"))
            if !fm.fileExists(atPath: indexURL.path) { try write(Data(), indexURL) }
        } catch { try? fm.removeItem(at: url); throw error }
    }
    func save(_ m: RecordManifest, frames: [RecordFrame], pcm: Data, video: Data, asr: RecordASR) throws {
        let dest = try take(m.key)
        var keys: [RecordKey] = try rows(indexURL)
        guard !video.isEmpty, frames.contains(where: { !$0.dropped }), !keys.contains(m.key),
              !fm.fileExists(atPath: dest.path), fm.fileExists(atPath: dest.deletingLastPathComponent().path)
        else { throw RecordFailure.invalid }
        let stage = root.appendingPathComponent("." + UUID().uuidString)
        try directory(stage)
        defer { try? fm.removeItem(at: stage) }
        try write(video, stage.appendingPathComponent("video.mp4"))
        try write(PCM16WAV.encode(pcm), stage.appendingPathComponent("audio.wav"))
        try write(lines(frames), stage.appendingPathComponent("frames.jsonl"))
        try write(JSONEncoder().encode(asr), stage.appendingPathComponent("asr.json"))
        try write(JSONEncoder().encode(m), stage.appendingPathComponent("manifest.json"))
        try fm.moveItem(at: stage, to: dest)
        keys.append(m.key)
        do { try write(lines(keys), indexURL) }
        catch { try? fm.removeItem(at: dest); throw error }
    }
}
#endif
