import XCTest
import KoeBridgeCore

final class TermCandidateTrialTests: XCTestCase {
    func testAllowlistedFixtureOnlyAfterConsent() {
        for source in TermCandidateTrial.allCases {
            XCTAssertTrue(source.candidates(confirmed: false, for: source.reference).isEmpty)
            XCTAssertEqual(source.candidates(confirmed: true, for: source.reference).count, 2)
            XCTAssertTrue(source.candidates(confirmed: true, for: source.reference + " ").isEmpty)
            XCTAssertTrue(source.notice.contains("上限は保証できません"))
            for other in TermCandidateTrial.allCases where source != other {
                XCTAssertTrue(source.candidates(confirmed: true, for: other.reference).isEmpty)
            }
        }
    }
}
