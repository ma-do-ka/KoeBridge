import XCTest
import KoeBridgeCore

final class SupportSnapshotTests: XCTestCase {
    func testNoFreeFields() {
        var outputs = Set<String>()
        for engine in [SupportSnapshot.Engine.apple, .gemini, .amivoice] {
            for mask in 0..<64 {
                let item = SupportSnapshot(engine: engine, automatic: mask & 1 != 0, pending: mask & 2 != 0,
                            recording: mask & 4 != 0, meeting: mask & 8 != 0, replay: mask & 16 != 0, historyIssue: mask & 32 != 0)
                XCTAssertEqual(item.text.split(separator: "\n").count, 8)
                XCTAssertTrue(item.text.hasPrefix("KoeBridge support v1\nconfigured_engine=" + engine.rawValue + "\n"))
                XCTAssertTrue(item.text.hasSuffix(mask & 32 != 0 ? "=yes" : "=no"))
                outputs.insert(item.text)
            }
        }
        XCTAssertEqual(outputs.count, 192)
    }
}
