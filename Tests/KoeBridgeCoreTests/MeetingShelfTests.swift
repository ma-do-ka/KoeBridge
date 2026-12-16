import Foundation
import XCTest
@testable import KoeBridgeCore

final class MeetingShelfTests: XCTestCase {
    private func row(partial: Bool) -> TranscriptRecord {
        .init(recordedAt: Date(timeIntervalSince1970: 1), engine: "fixture", text: "AB\ncd",
              isPartial: partial, delivery: partial ? .recognitionInterrupted : .automaticPasteDisabled,
              kind: "meeting")
    }
    func testSearchAndExport() throws {
        let entry = row(partial: true)
        let full = row(partial: false)
        XCTAssertEqual(MeetingShelf.matches([entry, full], query: "CD ab"), [entry, full])
        XCTAssertTrue(MeetingShelf.matches([entry, full], query: "cd nope").isEmpty)
        let data = try XCTUnwrap(MeetingShelf.export(entry, in: [entry]))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("途中結果"))
        XCTAssertTrue(text.hasSuffix(entry.text))
        XCTAssertFalse(text.contains(entry.engine))
        XCTAssertFalse(text.contains(entry.id.uuidString))
    }
    func testStaleOrMimicRows() {
        let entry = row(partial: true)
        for kind in ["Meeting", "meeting ", "ｍｅｅｔｉｎｇ"] {
            var changed = entry
            changed.kind = kind
            XCTAssertFalse(MeetingShelf.isMeeting(changed))
            XCTAssertNil(MeetingShelf.export(entry, in: [changed]))
        }
        var changed = entry
        changed.delivery = .partiallyDirect
        XCTAssertFalse(MeetingShelf.isMeeting(changed))
        XCTAssertNil(MeetingShelf.export(entry, in: [entry, entry]))
        XCTAssertNil(MeetingShelf.export(entry, in: []))
    }
    func testNoStopNoCloudNoImplicitConsent() {
        let entry = row(partial: false)
        for mask in 0..<16 {
            let allowed = MeetingShelf.mayResume(entry, in: [entry], local: mask & 1 != 0,
                         consent: mask & 2 != 0, permitted: mask & 4 != 0, busy: mask & 8 != 0)
            XCTAssertEqual(allowed, mask == 7)
        }
        XCTAssertFalse(MeetingShelf.mayResume(entry, in: [], local: true, consent: true, permitted: true, busy: false))
    }
}
