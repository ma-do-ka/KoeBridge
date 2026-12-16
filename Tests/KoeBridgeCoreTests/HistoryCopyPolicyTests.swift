import Foundation
import XCTest
import KoeBridgeCore

final class HistoryCopyPolicyTests: XCTestCase {
    func testSearchEditLeavesOriginalAlone() {
        let row = TranscriptRecord(recordedAt: Date(), engine: "fixture", text: "Alpha Beta",
                                   isPartial: true, delivery: .recognitionInterrupted)
        let found = HistorySearch.filter([row], query: "beta ALPHA")
        XCTAssertTrue(HistoryCopyPolicy.canCopy(row, in: found, draft: "Gamma"))
        XCTAssertFalse(HistoryCopyPolicy.canCopy(row, in: found, draft: "　 \n"))
        XCTAssertFalse(HistoryCopyPolicy.canCopy(row, in: [], draft: "Gamma"))
        XCTAssertFalse(HistoryCopyPolicy.canCopy(row, in: [row, row], draft: "Gamma"))
        XCTAssertEqual(found.first?.text, "Alpha Beta")
    }
}
