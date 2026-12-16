import XCTest
import KoeBridgeCore

final class PreferenceTransferTests: XCTestCase {
    func testClosedSchema() {
        var codes = Set<String>()
        for i in 0..<8 {
            let value = PreferenceTransfer(preview: i & 1 != 0, spacing: i & 2 != 0, punctuation: i & 4 != 0)
            XCTAssertEqual(PreferenceTransfer(code: value.code), value)
            codes.insert(value.code)
        }
        XCTAssertEqual(codes.count, 8)
        for input in ["", "KB-PREFS/1:00", "KB-PREFS/1:000 ", "KB-PREFS/2:100",
                      "KB-PREFS/1:10０", "KB-PREFS/1:102", "KB-PREFS/1:001\n"] {
            XCTAssertNil(PreferenceTransfer(code: input))
        }
    }
}
