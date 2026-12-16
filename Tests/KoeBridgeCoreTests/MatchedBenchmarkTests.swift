import XCTest
import KoeBridgeCore

final class MatchedBenchmarkTests: XCTestCase {
    typealias Bench = MatchedBenchmark
    private func sample(_ id: String = "a", digest: String? = String(repeating: "a", count: 64),
                        bytes: Int? = 1600, success: Bool = true,
                        cer: Double? = 0.2, latency: Double? = 40) -> Bench.Sample {
        .init(id: id, digest: digest, bytes: bytes, success: success, cer: cer, latency: latency)
    }

    func testUnmatchedRowsDoNotBecomeZero() {
        let a = sample()
        let left = [a, a, sample("b"), sample("c", success: false), sample("d", digest: nil)]
        let right = [a, sample("c"), sample("d"), sample("z")]
        let result = Bench.summarize(ids: ["a", "b", "c", "d"], left: left, right: right)
        XCTAssertEqual(result.missingOrDuplicate, 2)
        XCTAssertEqual(result.failed, 1)
        XCTAssertEqual(result.unverifiedPCM, 1)
        XCTAssertEqual(result.eligible, 0)
        XCTAssertEqual(result.cer.compared, 0)
        XCTAssertEqual(result.latency.compared, 0)
    }

    func testIdentityNeedsCanonicalDigestAndByteCount() {
        for value in [sample(digest: nil), sample(digest: "a"), sample(digest: String(repeating: "b", count: 64)),
                      sample(bytes: 1), sample(bytes: nil), sample(bytes: 1602)] {
            XCTAssertEqual(Bench.summarize(ids: ["a"], left: [sample()], right: [value]).unverifiedPCM, 1)
        }
        for value in [sample(digest: String(repeating: "A", count: 64)), sample(bytes: 0), sample(bytes: 3)] {
            XCTAssertEqual(Bench.summarize(ids: ["a"], left: [value], right: [value]).unverifiedPCM, 1)
        }
    }

    func testMatchingInvalidRecordedPCMFieldsAreExcluded() {
        let invalidDigests = [
            String(repeating: "a", count: 63),
            String(repeating: "a", count: 65),
            String(repeating: "g", count: 64),
            " " + String(repeating: "a", count: 64),
            "sha256:" + String(repeating: "a", count: 64)
        ]
        for digest in invalidDigests {
            let row = sample(digest: digest)
            let result = Bench.summarize(ids: ["a"], left: [row], right: [row])
            XCTAssertEqual(result.unverifiedPCM, 1)
            XCTAssertEqual(result.eligible, 0)
        }

        let row = sample(bytes: -2)
        let result = Bench.summarize(ids: ["a"], left: [row], right: [row])
        XCTAssertEqual(result.unverifiedPCM, 1)
        XCTAssertEqual(result.eligible, 0)
    }

    func testIndependentDenominatorsAndSymmetry() {
        let left = [sample(cer: nil), sample("b", cer: 0, latency: .nan), sample("c", cer: 1.2, latency: 80),
                    sample("d", cer: .infinity, latency: -2)]
        let right = [sample("d"), sample("c"), sample("b"), sample()]
        let ids: Set<String> = ["a", "b", "c", "d"]
        let result = Bench.summarize(ids: ids, left: left, right: right)
        XCTAssertEqual(result.eligible, 4)
        XCTAssertEqual(result.cer.compared, 2)
        XCTAssertEqual(result.cer.leftLower, 1)
        XCTAssertEqual(result.cer.rightLower, 1)
        XCTAssertEqual(result.latency.compared, 2)
        XCTAssertEqual(result.latency.tie, 1)
        XCTAssertEqual(result.latency.rightLower, 1)
        XCTAssertEqual(Bench.summarize(ids: ids, left: right, right: left).latency.leftLower, 1)
    }
}
