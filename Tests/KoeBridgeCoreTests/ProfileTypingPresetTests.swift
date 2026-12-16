import Foundation
import XCTest
import KoeBridgeCore

final class ProfileTypingPresetTests: XCTestCase {
    func testBoundedLocalPreview() {
        let input = "変更点について。は"
        XCTAssertEqual(ProfileTypingPreset.plain.preview(input), input)
        XCTAssertEqual(ProfileTypingPreset.tidy.preview(input), "変更点については")
        XCTAssertNil(ProfileTypingPreset.plain.preview("　"))
        XCTAssertNil(ProfileTypingPreset.tidy.preview(String(repeating: "x", count: 4097)))
    }
    func testOnlyNamedProfileAndOnlyOneField() {
        let original = AppProfile(bundleIdentifier: "test.fixture", displayName: "fixture",
                                  engine: "local", audioRecheckEnabled: false)
        var expected = original
        expected.textContextCheckEnabled = true
        XCTAssertEqual(ProfileTypingPreset.tidy.applying(to: original, id: original.id), expected)
        XCTAssertNil(ProfileTypingPreset.tidy.applying(to: original, id: UUID()))
        XCTAssertNil(original.textContextCheckEnabled)
    }
}
