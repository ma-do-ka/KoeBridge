import Foundation
import XCTest
@testable import KoeBridgeCore

final class TakeRecoveryTests: XCTestCase {
    private func record(_ delivery: TranscriptRecord.Delivery, partial: Bool = false,
                        kind: String? = nil) -> TranscriptRecord {
        .init(recordedAt: Date(timeIntervalSince1970: 10), engine: "fixture", text: "fixture",
              isPartial: partial, delivery: delivery, kind: kind)
    }

    func testEveryDeliveryBucket() {
        let groups: [(TakeRecovery.Disposition, [TranscriptRecord.Delivery])] = [
            (.omitted, [.pending, .verifiedInserted, .automaticPasteDisabled]),
            (.manual, [.blockedFocus, .missingPermission, .insertionUnavailable, .cancelledDelivery]),
            (.inspect, [.partiallyDirect, .attemptedUnconfirmed, .interruptedDelivery, .recognitionInterrupted, .reviewRequired])
        ]
        for (expected, deliveries) in groups {
            for delivery in deliveries {
                let row = record(delivery)
                XCTAssertEqual(TakeRecovery.disposition(row), expected)
                XCTAssertEqual(TakeRecovery.Intent(for: row.id, rows: [row], revision: 1) != nil, expected == .manual)
            }
        }
    }

    func testInspectionDoesNotAuthorizeRetry() {
        for status in [TranscriptReview.Status.incomplete, .needsReview] {
            let held = TranscriptRecord(recordedAt: Date(), engine: "fixture", text: "fixture",
                    isPartial: false, delivery: .blockedFocus, review: .init(status: status, note: "fixture"))
            XCTAssertEqual(TakeRecovery.disposition(held), .inspect)
        }
        for kind in ["meeting", " Meeting ", "ｍｅｅｔｉｎｇ", ""] {
            XCTAssertEqual(TakeRecovery.disposition(record(.blockedFocus, kind: kind)), .inspect)
        }
        XCTAssertEqual(TakeRecovery.disposition(record(.blockedFocus, partial: true)), .inspect)
        XCTAssertEqual(TakeRecovery.disposition(record(.automaticPasteDisabled, partial: true)), .inspect)
    }

    func testIntentRejectsExpiryMutationAndDuplicateIDs() throws {
        let row = record(.missingPermission)
        let now = ContinuousClock.now
        let intent = try XCTUnwrap(TakeRecovery.Intent(for: row.id, rows: [row], revision: 2, now: now))
        XCTAssertEqual(intent.resolve(in: [row], revision: 2, now: now), row)
        XCTAssertNil(intent.resolve(in: [row], revision: 2, now: now.advanced(by: .seconds(120))))
        XCTAssertNil(intent.resolve(in: [row], revision: 3, now: now))
        XCTAssertNil(intent.resolve(in: [row, row], revision: 2, now: now))
        XCTAssertNil(intent.resolve(in: [], revision: 2, now: now))
        var partial = row
        partial.delivery = .partiallyDirect
        XCTAssertNil(intent.resolve(in: [partial], revision: 2, now: now))
    }

    func testLegacyDecodeAndUnchangedEncoding() throws {
        let input = try JSONEncoder().encode(record(.interruptedDelivery))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: input) as? [String: Any])
        json.removeValue(forKey: "retranscriptions")
        let old = try JSONDecoder().decode(TranscriptRecord.self, from: JSONSerialization.data(withJSONObject: json))
        let before = old
        XCTAssertEqual(TakeRecovery.disposition(old), .inspect)
        XCTAssertEqual(old, before)
        XCTAssertEqual(try JSONDecoder().decode(TranscriptRecord.self, from: JSONEncoder().encode(old)), old)
    }
}
