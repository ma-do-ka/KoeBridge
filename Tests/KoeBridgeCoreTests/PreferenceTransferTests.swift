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

    func testModeRoundTripsWithEveryFlagCombination() {
        var codes = Set<String>()
        for mode in AppleRecognitionMode.allCases {
            for i in 0..<8 {
                let value = PreferenceTransfer(preview: i & 1 != 0, spacing: i & 2 != 0,
                                               punctuation: i & 4 != 0, appleRecognitionMode: mode)
                XCTAssertEqual(PreferenceTransfer(code: value.code), value)
                codes.insert(value.code)
            }
        }
        XCTAssertEqual(codes.count, 16)
        XCTAssertNil(PreferenceTransfer(code: "KB-PREFS/2:0002"))
        XCTAssertNil(PreferenceTransfer(code: "KB-PREFS/1:0001"))
        XCTAssertNil(PreferenceTransfer(code: "KB-PREFS/1:000")?.appleRecognitionMode)
    }

    func testAppleRecognitionModeDefaultsAndPersistence() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertNil(defaults.object(forKey: "appleRecognitionMode"))
        XCTAssertEqual(AppleRecognitionMode.load(from: defaults), .accuracy)
        for mode in AppleRecognitionMode.allCases {
            mode.save(to: defaults)
            XCTAssertEqual(defaults.string(forKey: "appleRecognitionMode"), mode.rawValue)
            XCTAssertEqual(AppleRecognitionMode.load(from: defaults), mode)
        }
        defaults.set("hybrid", forKey: "appleRecognitionMode")
        XCTAssertEqual(AppleRecognitionMode.load(from: defaults), .accuracy)
    }
}
