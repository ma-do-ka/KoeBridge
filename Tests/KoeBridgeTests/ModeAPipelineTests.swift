#if os(macOS) && DEBUG
import CryptoKit
import Foundation
import Testing
import KoeBridgeCore
@testable import KoeBridge

private let stageNames = ["apple_raw", "adopted", "agent_formatted", "reviewed", "post_processed", "delivered"]

private func digestFields(_ value: String) -> String {
    let data = Data(value.utf8)
    let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    return "bytes=\(data.count) sha256=\(hex)"
}

struct ModeAUnitTests {
    private func check(_ text: String, bytes: Int, hex: String) {
        let id = UUID()
        var hash = ModeAStageHash(audio: .init(), bytes: 0, dropped: 0)
        hash.sample(.appleRaw, text)
        #expect(hash.lines(takeID: id)[1] == "stage=apple_raw takeID=\(id) bytes=\(bytes) sha256=\(hex)")
    }

    @Test func empty() {
        check("", bytes: 0, hex: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    @Test func knownVector() {
        check("abc", bytes: 3, hex: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func unnormalizedGraphemes() {
        check("か\u{3099}👩‍💻", bytes: 17, hex: "4d356588f299884f8b44bfec0fb36128bf98caf20c895c5a30e7de72292ce657")
    }

    @Test func millionBytes() {
        check(String(repeating: "a", count: 1_000_000), bytes: 1_000_000,
              hex: "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    @Test func fixedOrder() {
        #expect(ModeAStageHash.Stage.allCases.map(\.rawValue) == stageNames)
    }

    @Test func allMissing() {
        let id = UUID()
        let hash = ModeAStageHash(audio: .init(), bytes: 0, dropped: 0)
        #expect(Array(hash.lines(takeID: id).dropFirst()) == stageNames.map { "stage=\($0) takeID=\(id) missing" })
    }

    @Test func noChunks() {
        #expect(RescueAudioSummary().fields(bytes: 0, dropped: 0) ==
            "bytes=0 chunks=0 even=0 odd=0 gaps=0 duplicates=0 droppedChunks=0 droppedBuffers=missing conversionErrors=missing interrupted=missing")
    }

    @Test func oneUntaggedChunk() {
        var audio = RescueAudioSummary()
        audio.retain(bytes: 3, sequence: nil)
        audio.captureLosses = (0, 0, false)
        #expect(audio.fields(bytes: 3, dropped: 0) ==
            "bytes=3 chunks=1 even=0 odd=1 gaps=missing duplicates=missing droppedChunks=0 droppedBuffers=0 conversionErrors=0 interrupted=0")
    }

    @Test func reversedWithHolesAndDuplicates() {
        var audio = RescueAudioSummary()
        for _ in 1...5 { _ = audio.producer.next() }
        for (seq, size) in [(4, 4), (3, 3), (1, 2), (1, 2), (1, 2)] {
            audio.retain(bytes: size, sequence: seq)
        }
        audio.captureLosses = (3, 4, true)
        #expect(audio.fields(bytes: 13, dropped: 2) ==
            "bytes=13 chunks=5 even=4 odd=1 gaps=2 duplicates=2 droppedChunks=2 droppedBuffers=3 conversionErrors=4 interrupted=1")
    }
}

// Each test owns its consent and writer. No shared diagnostic settings are mutated.
@MainActor private final class StageSink {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let consent = InputDiagnosticConsent(enabled: true)
    private lazy var store = DiagnosticFileStore(fileURL: root.appendingPathComponent("events"))
    private lazy var writer = DiagnosticWriter(main: store, microphone: store)
    var submitted = 0

    func trace(_ id: UUID, enabled: Bool = true) throws -> InputDiagnosticTrace {
        InputDiagnosticTrace(takeID: id, consent: try #require(consent.token),
            permits: { self.consent.allows($0) }, write: { render, token in
                guard self.consent.allows(token) else { return }
                for line in render() where line.hasPrefix("stage=") {
                    self.submitted += 1
                    DiagnosticLog.record({ line }, enabled: { enabled }, writer: self.writer)
                }
            })
    }

    func read() throws -> [String] {
        writer.flush()
        #expect(writer.failedBatchCount == 0)
        guard FileManager.default.fileExists(atPath: store.fileURL.path) else { return [] }
        return try String(contentsOf: store.fileURL, encoding: .utf8).split(separator: "\n").map {
            String($0.drop(while: { $0 != " " }).dropFirst())
        }
    }

    func close() {
        writer.flush()
        try? FileManager.default.removeItem(at: root)
    }
}

private enum Offline: Error { case synthetic }

@MainActor struct ModeAMockTests {
    @Test func disabledWriter() throws {
        let sink = StageSink()
        defer { sink.close() }
        let trace = try sink.trace(UUID(), enabled: false)
        trace.beginRescue(audio: .init(), bytes: 0, dropped: 0)
        trace.sample(.appleRaw, "abc")
        trace.finish()
        #expect(sink.submitted == 7)
        let lines = try sink.read()
        #expect(lines.isEmpty)
    }

    @Test func alternatingTakes() throws {
        let sink = StageSink()
        defer { sink.close() }
        let a = try sink.trace(UUID())
        let b = try sink.trace(UUID())
        a.beginRescue(audio: .init(), bytes: 2, dropped: 0)
        b.beginRescue(audio: .init(), bytes: 4, dropped: 0)
        a.sample(.appleRaw, "a")
        b.sample(.appleRaw, "b")
        a.sample(.delivered, "aa")
        b.sample(.delivered, "bb")
        b.finish()
        a.finish()
        let lines = try sink.read()
        try #require(lines.count == 14)
        for (offset, trace, value, bytes) in [(0, b, "b", 4), (7, a, "a", 2)] {
            let group = Array(lines[offset..<(offset + 7)])
            #expect(group.allSatisfy { $0.contains(" takeID=\(trace.takeID) ") })
            #expect(group[0].contains(" bytes=\(bytes) "))
            #expect(group[1].hasSuffix(digestFields(value)))
            #expect(group[6].hasSuffix(digestFields(value + value)))
        }
    }

    @Test func producerLosses() async throws {
        let sink = StageSink()
        defer { sink.close() }
        let take = DictationTake(preferred: .gemini, style: .verbatim, japaneseHint: false,
            vocabulary: [], shouldPaste: false, options: .init())
        take.inputDiagnostics = try sink.trace(take.id)
        var sessions: [String] = []
        take.recordSession = { sessions.append($0()) }
        take.captureDrainedCleanly = true
        take.stoppingAt = Date()
        var audio = RescueAudioSummary()
        audio.captureLosses = (2, 3, false)
        let packets = (1...6).map { CapturePacket(pcm: Data(count: $0), producerSequence: audio.producer.next()) }
        take.rescueAudio = audio
        let stream = AsyncStream<CapturePacket> { continuation in
            for index in [3, 0, 3, 4] { continuation.yield(packets[index]) }
            continuation.finish()
        }
        _ = try await take.transcribeLive(stream, send: { _ in }, finish: { throw Offline.synthetic }, rescue: {
            take.rescuePlaybackStarted()
            return "a"
        })
        take.inputDiagnostics?.finish()
        let lines = try sink.read()
        #expect(lines.first == "stage=audio takeID=\(take.id) bytes=14 chunks=4 even=2 odd=2 gaps=3 duplicates=1 droppedChunks=0 droppedBuffers=2 conversionErrors=3 interrupted=0")
        #expect(sessions == [
            "gemini transmit failed; attempting Apple on-device recovery"])
    }

    @Test func ineligibleStreamingSealDoesNotClaimPostProcessing() async {
        let context = TakeStreamingContext(postProcessEligible: false) { text in
            (text: text + "P", applied: true)
        }
        context.ingest(finalizedPrefix: "救済文。")
        let outcome = await context.seal(finalText: "救済文。", markFallback: { _ in
            Issue.record("ineligible streaming must not arm post-process fallback")
        })
        #expect(!outcome.degraded)
        #expect(!outcome.postProcessingExecuted)
        #expect(outcome.appliedSentences == 0)
        #expect(outcome.processedText == outcome.rawText)
    }

    @Test func rescueTraceBeginsOnlyAfterPlaybackStarts() throws {
        let sink = StageSink()
        defer { sink.close() }
        let take = DictationTake(preferred: .gemini, style: .verbatim, japaneseHint: false,
            vocabulary: [], shouldPaste: false, options: .init())
        take.inputDiagnostics = try sink.trace(take.id)
        take.rescueAudio = RescueAudioSummary()
        take.inputDiagnostics?.finishRescueIfNeeded()
        #expect(try sink.read().isEmpty)
    }

    @Test func rescueFailureBeforePlaybackEmitsNoRows() async throws {
        let sink = StageSink()
        defer { sink.close() }
        let take = DictationTake(preferred: .gemini, style: .verbatim, japaneseHint: false,
            vocabulary: [], shouldPaste: false, options: .init())
        take.inputDiagnostics = try sink.trace(take.id)
        var sessions: [String] = []
        take.recordSession = { sessions.append($0()) }
        take.rescueAudio = RescueAudioSummary()
        take.stoppingAt = Date()
        take.captureDrainedCleanly = true
        let packet = CapturePacket(pcm: Data(count: 2),
            producerSequence: take.rescueAudio?.producer.next())
        let stream = AsyncStream<CapturePacket> { $0.yield(packet); $0.finish() }
        do {
            _ = try await take.transcribeLive(stream, send: { _ in },
                finish: { throw Offline.synthetic },
                rescue: { throw Offline.synthetic })
            Issue.record("synthetic rescue must fail before playback starts")
        } catch Offline.synthetic {
        }
        take.inputDiagnostics?.finish()
        #expect(try sink.read().isEmpty)
        #expect(sessions == [
            "gemini transmit failed; attempting Apple on-device recovery"])
    }

}

@MainActor struct ModeAIntegrationTests {
    // Agent formatting and whole-take post-processing are mutually exclusive.
    // Use distinct values at every reachable boundary in each path.
    private func run(style: TranscriptionStyle, rescue: Bool = true, suffix: String = "P",
                     process: Bool = true) async throws -> [String] {
        let sink = StageSink()
        defer { sink.close() }
        var sessions: [String] = []
        var preparation = VoiceController.PreparationEnvironment()
        preparation.makeInputTrace = { _ in nil }
        preparation.recordSession = { sessions.append($0()) }
        let controller = VoiceController(preparation: preparation, storageDirectory: sink.root)
        let take = DictationTake(preferred: .gemini, style: style, japaneseHint: false,
            vocabulary: [], shouldPaste: true, options: .init(),
            snippets: [.init(trigger: "XYZ", template: "expanded")])
        take.postProcessEnabled = process
        take.stoppingAt = Date()
        take.captureDrainedCleanly = true
        take.inputDiagnostics = try sink.trace(take.id)
        take.rescueAudio = RescueAudioSummary()
        var meter = AudioActivityMeter()
        Array(repeating: Float(0.1), count: 4 * AudioActivityMeter.frameSamples).withUnsafeBufferPointer {
            meter.observe($0)
        }
        take.acousticEvidence = meter.evidence
        let packet = CapturePacket(pcm: Data(count: 2), producerSequence: take.rescueAudio?.producer.next())
        let stream = AsyncStream<CapturePacket> { $0.yield(packet); $0.finish() }
        let raw = "前 後。次にXYZ"
        let adopted = "前後。次にXYZ"
        let formatted = "前後。\n次にXYZ"
        let reviewed = (style == .agent ? formatted : adopted) + "R"
        let processed = process && style != .agent ? reviewed + suffix : nil
        let delivered = (processed ?? reviewed).replacingOccurrences(of: "XYZ", with: "expanded")
        var inserted: [String] = []
        var rescues = 0
        var requests = 0
        await controller.transmitForTesting(stream, take: take, pipeline: .init(id: take.id,
            finish: {
                if rescue { throw Offline.synthetic }
                return raw
            }, rescue: {
                rescues += 1
                return raw
            }, review: { $0 + "R" }, process: {
                requests += 1
                return $0 + suffix
            }, insert: { inserted.append($0) }))
        #expect(rescues == (rescue ? 1 : 0))
        #expect(requests == (processed == nil ? 0 : 1))
        #expect(inserted.map(digestFields) == [digestFields(delivered)])
        #expect(sessions.contains {
            $0.hasPrefix("session resolved; success=true accepted=")
        })
        let lines = try sink.read()
        guard rescue else {
            #expect(sink.submitted == 0)
            return lines
        }
        try #require(lines.count == 7)
        #expect(lines[0].hasPrefix("stage=audio takeID=\(take.id) bytes=2 chunks=1 "))
        let expected: [String?] = [raw, adopted, style == .agent ? formatted : nil, reviewed, processed, delivered]
        let fields = expected.map { $0.map(digestFields) ?? "missing" }
        for index in stageNames.indices {
            #expect(lines[index + 1] == "stage=\(stageNames[index]) takeID=\(take.id) \(fields[index])")
        }
        return lines.dropFirst().map { String($0.split(separator: " ", maxSplits: 2).last ?? "") }
    }

    @Test func agentFormatsButSkipsPostProcessing() async throws {
        let fields = try await run(style: .agent)
        #expect(fields[4] == "missing")
    }

    @Test func changedPostResponseOnlyAffectsTail() async throws {
        let a = try await run(style: .verbatim)
        let b = try await run(style: .verbatim, suffix: "Q")
        #expect(a.prefix(4) == b.prefix(4))
        #expect(a[4] != b[4])
        #expect(a[5] != b[5])
    }

    @Test func skippedIntermediatesRemainMissing() async throws {
        let fields = try await run(style: .verbatim, process: false)
        #expect(fields[2] == "missing")
        #expect(fields[4] == "missing")
    }

    @Test func successfulGeminiHasNoRescueRows() async throws {
        let lines = try await run(style: .verbatim, rescue: false)
        #expect(lines.isEmpty)
    }
}
#endif
