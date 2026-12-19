#if os(macOS)
import Foundation
import Testing
import KoeBridgeCore
@testable import KoeBridge

@MainActor struct ModeAStageHashTests {
    private enum SyntheticFailure: Error { case offline }

    private final class Sink {
        var consent = InputDiagnosticConsent(enabled: true)
        var lines: [String] = []

        @MainActor func makeTrace(_ id: UUID) throws -> InputDiagnosticTrace {
            InputDiagnosticTrace(takeID: id, consent: try #require(consent.token),
                permits: { self.consent.allows($0) },
                write: { render, token in
                    if self.consent.allows(token) { self.lines += render().filter { $0.hasPrefix("stage=") } }
                })
        }
    }

    @Test func orderedUTF8DigestsAndMissingStages() throws {
        let sink = Sink()
        let id = UUID()
        let trace = try sink.makeTrace(id)
        trace.beginRescue(audio: .init(), bytes: 0, dropped: 0)
        trace.sample(.delivered, "")
        trace.sample(.appleRaw, "\u{3042}")
        trace.finish()
        trace.finish()
        let names = ["audio", "apple_raw", "adopted", "agent_formatted", "reviewed", "post_processed", "delivered"]
        try #require(sink.lines.count == names.count)
        for (index, name) in names.enumerated() {
            #expect(sink.lines[index].hasPrefix("stage=\(name) takeID=\(id.uuidString) "))
        }
        #expect(sink.lines[1].hasSuffix("bytes=3 sha256=dc5a4d3d82f7e15792959dc661538ae0e541ce66494516f5c9cfd9cd3308494d"))
        #expect(sink.lines[2...5].allSatisfy { $0.hasSuffix(" missing") })
        #expect(sink.lines[6].hasSuffix("bytes=0 sha256=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"))
        #expect(sink.lines.allSatisfy { !$0.contains("\u{3042}") && !$0.contains("\n") })
    }

    @Test func eachStageKeepsItsOwnSample() throws {
        let sink = Sink()
        let trace = try sink.makeTrace(UUID())
        trace.beginRescue(audio: .init(), bytes: 0, dropped: 0)
        trace.sample(.appleRaw, "a")
        trace.sample(.adopted, "bb")
        trace.sample(.agentFormatted, "ccc")
        trace.sample(.reviewed, "dddd")
        trace.sample(.postProcessed, "eeeee")
        trace.sample(.delivered, "ffffff")
        trace.finish()
        try #require(sink.lines.count == 7)
        for index in 1...6 {
            #expect(sink.lines[index].contains(" bytes=\(index) sha256="))
        }
    }

    @Test func interleavedTakesStaySeparate() throws {
        let sink = Sink()
        let a = try sink.makeTrace(UUID())
        let b = try sink.makeTrace(UUID())
        a.beginRescue(audio: .init(), bytes: 2, dropped: 0)
        b.beginRescue(audio: .init(), bytes: 4, dropped: 0)
        a.sample(.appleRaw, "x")
        b.sample(.appleRaw, "yy")
        b.finish()
        a.sample(.adopted, "zzz")
        a.finish()
        let first = sink.lines.filter { $0.contains(a.takeID.uuidString) }
        let second = sink.lines.filter { $0.contains(b.takeID.uuidString) }
        try #require(first.count == 7 && second.count == 7)
        #expect(first[1].contains(" bytes=1 ") && first[2].contains(" bytes=3 "))
        #expect(second[1].contains(" bytes=2 ") && second[2].hasSuffix(" missing"))
    }

    @Test func disabledAndRevokedConsentWriteNothing() throws {
        let sink = Sink()
        let disabled = try sink.makeTrace(UUID())
        let revoked = try sink.makeTrace(UUID())
        revoked.beginRescue(audio: .init(), bytes: 2, dropped: 0)
        revoked.sample(.appleRaw, "x")
        sink.consent.setEnabled(false)
        disabled.beginRescue(audio: .init(), bytes: 2, dropped: 0)
        disabled.sample(.appleRaw, "x")
        disabled.finish()
        sink.consent.setEnabled(true)
        revoked.finish()
        #expect(sink.lines.isEmpty)
    }

    @Test func producerGapsDuplicatesParityAndLosses() {
        var audio = RescueAudioSummary()
        let first = audio.producer.next()
        _ = audio.producer.next()
        let third = audio.producer.next()
        audio.retain(bytes: 1, sequence: first)
        audio.retain(bytes: 2, sequence: third)
        audio.retain(bytes: 2, sequence: third)
        audio.captureLosses = (2, 3, true)
        let fields = audio.fields(bytes: 5, dropped: 4)
        #expect(fields == "bytes=5 chunks=3 even=2 odd=1 gaps=1 duplicates=1 droppedChunks=4 droppedBuffers=2 conversionErrors=3 interrupted=1")
    }

    @Test func onlyGeminiRecoveryEmitsStages() async throws {
        for engine in [RecognitionMode.gemini, .amivoice] {
            for failure in ["none", "send", "finish"] {
                let sink = Sink()
                let take = DictationTake(preferred: engine, style: .verbatim, japaneseHint: false,
                    vocabulary: [], shouldPaste: false, options: .init(textContextCheckEnabled: false))
                take.inputDiagnostics = try sink.makeTrace(take.id)
                var sessions: [String] = []
                take.recordSession = { sessions.append($0()) }
                take.rescueAudio = RescueAudioSummary()
                take.stoppingAt = Date()
                take.captureDrainedCleanly = true
                let packet = CapturePacket(pcm: Data(count: 2), producerSequence: take.rescueAudio?.producer.next())
                let stream = AsyncStream<CapturePacket> { $0.yield(packet); $0.finish() }
                _ = try await take.transcribeLive(stream, cloudEngine: engine, send: { _ in
                    if failure == "send" { throw SyntheticFailure.offline }
                },
                    finish: {
                        if failure == "finish" { throw SyntheticFailure.offline }
                        return "x"
                    }, rescue: {
                        take.rescuePlaybackStarted()
                        return "yy"
                    })
                take.inputDiagnostics?.finish()
                if engine == .gemini && failure != "none" {
                    try #require(sink.lines.count == 7)
                    #expect(sink.lines[0].contains("bytes=2 chunks=1 even=1 odd=0 gaps=0 duplicates=0"))
                    #expect(sink.lines[1].contains("stage=apple_raw") && sink.lines[1].contains(" bytes=2 "))
                } else {
                    #expect(sink.lines.isEmpty)
                }
                if failure == "none" {
                    #expect(sessions.isEmpty)
                } else {
                    #expect(sessions == [
                        "\(engine.rawValue) transmit failed; attempting Apple on-device recovery"])
                }
            }
        }
    }
}
#endif
