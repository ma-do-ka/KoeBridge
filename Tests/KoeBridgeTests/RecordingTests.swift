#if os(macOS)
import Foundation
import XCTest
@testable import KoeBridge

final class RecordingTests: XCTestCase {
    let store = RecordingStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    override func tearDown() { try? FileManager.default.removeItem(at: store.root) }

    func session(_ wall: String = "2026-01-01T00:00:00.000Z") throws -> RecordSession {
        let time = RecordTime(mono_ns: 0, wall_iso: wall)
        let s = RecordSession(uuid: UUID(), start: time, devices: .init(camera: "c", cameraID: "1", microphone: "m"),
            consent: .init(id: UUID(), accepted: time, version: "test"))
        try store.create(s)
        return s
    }
    func testSession() throws {
        let s = try session()
        let dir = try store.folder(s.id)
        let file = dir.appendingPathComponent("session.json")
        XCTAssertEqual(try store.read(file) as RecordSession, s)
        for url in [store.root, store.sessions, dir, file, store.indexURL] {
            let attributes = try store.fm.attributesOfItem(atPath: url.path)
            XCTAssertEqual(attributes[.posixPermissions] as? Int, [file, store.indexURL].contains(url) ? 0o600 : 0o700)
        }
    }
}
extension RecordingTests {
    func testHostTimeline() throws {
        let start = try session().start
        let rows = try [0,40,80,240].enumerated().map { try start.frame($0.offset, pts: Int64($0.element)*1_000_000, dropped: false) }
        XCTAssertEqual(rows.last?.wall_iso, "2026-01-01T00:00:00.240Z")
        XCTAssertTrue(RecordCadence.measure(Array(rows.prefix(3))).passed)
        let stats = RecordCadence.measure(rows)
        XCTAssertFalse(stats.passed)
        XCTAssertEqual(stats.gaps, 1)
        XCTAssertEqual(stats.missingNS, 120_000_000)
        XCTAssertThrowsError(try start.at(-1))
    }
}
extension RecordingTests {
    func testRetentionMatrix() throws {
        for (capacity, age) in [(true,false), (false,true), (true,true)] {
            for protected in [false,true] {
                let old = try session()
                let next = try session("2026-01-02T00:00:00.000Z")
                let recent = try session("2026-04-03T00:00:00.000Z")
                try store.protect(old.id, protected)
                let now = try XCTUnwrap(RecordTime.iso.date(from: recent.start.wall_iso))
                let limit = try store.size(store.root) - (capacity ? 1 : 0)
                try store.prune(now: age ? now : now.addingTimeInterval(-86400*10), limit: limit)
                let ids = try store.catalog().map(\.id)
                XCTAssertEqual(ids.contains(old.id), protected)
                XCTAssertEqual(ids.contains(next.id), !age && !protected)
                XCTAssertTrue(ids.contains(recent.id))
                try store.deleteAll()
                XCTAssertTrue(try store.catalog().isEmpty)
            }
        }
    }
}
extension RecordingTests {
    func testCorpus() throws {
        let s = try session()
        let frames = try [0,40,80,200].enumerated().map { try s.start.frame($0.offset, pts: Int64($0.element)*1_000_000, dropped: false) }
        let end = try s.start.at(250_000_000)
        let key = RecordKey(session: s.id, take: 1)
        let m = RecordManifest(key: key, start: s.start, audioStart: s.start, audioEnd: end, devices: s.devices,
            consentID: s.consent.id, label: nil, cadence: .measure(frames), frameCount: frames.count, version: "test", build: "0")
        let a = RecordASR(start: end, end: end, final: nil, partials: [], errorKind: "empty")
        try store.save(m, frames: frames, pcm: Data(count: 8000), video: Data([1]), asr: a)
        let folder = try store.take(key)
        XCTAssertEqual(try store.read(folder.appendingPathComponent("manifest.json")) as RecordManifest, m)
        XCTAssertEqual(try store.read(folder.appendingPathComponent("asr.json")) as RecordASR, a)
        XCTAssertEqual(try store.inspect().failed, 1)
        XCTAssertEqual(try store.inspect().gaps, 1)
        let file = folder.appendingPathComponent("frames.jsonl")
        try store.write(store.lines(Array(frames.reversed())), file)
        XCTAssertThrowsError(try store.inspect())
        try store.fm.removeItem(at: file)
        XCTAssertThrowsError(try store.inspect())
        try store.delete(s.id, number: 1)
        XCTAssertEqual(try store.inspect().takes, 0)
        XCTAssertFalse(store.fm.fileExists(atPath: folder.path))
    }
}
#endif
