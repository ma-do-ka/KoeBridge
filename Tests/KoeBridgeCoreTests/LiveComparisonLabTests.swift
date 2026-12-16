import Foundation
import XCTest
@testable import KoeBridgeCore

final class LiveComparisonLabTests: XCTestCase {
    typealias Lab = LiveComparisonLab

    func testDefaultIsUnchangedAndReadableNeverUsesOne() throws {
        for style in TranscriptionStyle.allCases {
            XCTAssertEqual(try Lab.setup(liveOne: false, style: style),
                           try GeminiWire.setup(vocabulary: [], style: style, japaneseHint: true))
            XCTAssertEqual(try Lab.run(style: style).model, "models/gemini-3.5-transcribe-live")
        }
        XCTAssertThrowsError(try Lab.run(liveOne: true, style: .readable))
    }

    func testExplicitOneHandlesReplayAndLongPauseWithoutAcceptingInterimOrSilence() throws {
        for style in [TranscriptionStyle.verbatim, .agent] {
            let result = try Lab.run(liveOne: true, style: style)
            XCTAssertEqual(result.model, "models/gemini-transcribe-live-1")
            XCTAssertEqual(result.acceptedSegments, 2)
            XCTAssertEqual(result.replaysIgnored, 1)
            XCTAssertTrue(result.interimHeld)
            XCTAssertTrue(result.silenceHeld)
            XCTAssertEqual(result.gapSeconds, 60)
            let raw = try Lab.setup(liveOne: true, style: style)
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
            let setup = try XCTUnwrap(root["setup"] as? [String: Any])
            let audio = try XCTUnwrap(setup["inputAudioTranscription"] as? [String: Any])
            XCTAssertNil(audio["customVocabulary"])
            XCTAssertEqual(audio["mode"] as? String, "VERBATIM")
        }
    }

    func testTextOnlyEqualityCannotProveReplay() throws {
        var probe = Lab.Probe()
        let frame = #"{"serverContent":{"inputTranscription":{"text":"A"}}}"#
        try probe.receive(frame, at: 1)
        try probe.receive(frame, at: 1)
        XCTAssertEqual(probe.assembler.finalCount, 2)
        XCTAssertEqual(probe.replays, 0)
    }

    func testBadFixturesRejectAndNeverCauseAnotherAttempt() throws {
        for frame in ["{}", "[]", "!", #"{"goAway":{}}"#, #"{"error":{"code":429}}"#,
                      #"{"serverContent":{"inputTranscription":{"text":true}}}"#] {
            var probe = Lab.Probe()
            XCTAssertThrowsError(try probe.receive(frame, at: 0))
            XCTAssertEqual(probe.assembler.finalCount, 0)
        }
        var probe = Lab.Probe()
        try probe.receive(Lab.first, at: 1)
        XCTAssertThrowsError(try probe.receive(Lab.later, at: 0))
        XCTAssertThrowsError(try probe.receive(Lab.first.replacingOccurrences(of: #""A""#, with: #""C""#), at: 2))
    }

    func testInterimAndQuietHaveNoFinal() throws {
        var probe = Lab.Probe()
        try probe.receive(Lab.interim, at: 0)
        try probe.receive(Lab.silence, at: 60)
        XCTAssertEqual(probe.assembler.finalCount, 0)
        XCTAssertEqual(probe.assembler.interim, "B")
    }
}
