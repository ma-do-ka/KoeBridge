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
#endif
