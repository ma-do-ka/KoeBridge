#if os(macOS)
import CryptoKit
import Foundation

// Keep the producer ordinal attached across the existing bounded stream.
// Untagged streams (including fixtures) provide no sequence evidence.
protocol LivePCMChunk: Sendable {
    var pcm: Data { get }
    var producerSequence: Int? { get }
}

extension Data: LivePCMChunk {
    var pcm: Data { self }
    var producerSequence: Int? { nil }
}

struct CapturePacket: LivePCMChunk {
    let pcm: Data
    let producerSequence: Int?
}

final class PCMOrdinal: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }

    var produced: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

struct RescueAudioSummary {
    var producer = PCMOrdinal()
    var captureLosses: (buffers: Int, conversions: Int, interrupted: Bool)?
    private var sequences = Set<Int>()
    private var chunks = 0
    private var odd = 0
    private var duplicates = 0
    private var untagged = false

    mutating func retain(bytes: Int, sequence: Int?) {
        chunks += 1
        odd += bytes % 2
        guard let sequence else { untagged = true; return }
        if !sequences.insert(sequence).inserted { duplicates += 1 }
    }

    func fields(bytes: Int, dropped: Int) -> String {
        let produced = producer.produced
        let sequence = untagged ? "gaps=missing duplicates=missing"
            : "gaps=\(produced - sequences.count) duplicates=\(duplicates)"
        let losses = captureLosses.map {
            "droppedBuffers=\($0.buffers) conversionErrors=\($0.conversions) interrupted=\($0.interrupted ? 1 : 0)"
        } ?? "droppedBuffers=missing conversionErrors=missing interrupted=missing"
        return "bytes=\(bytes) chunks=\(chunks) even=\(chunks - odd) odd=\(odd) \(sequence) droppedChunks=\(dropped) \(losses)"
    }
}

struct ModeAStageHash {
    enum Stage: String, CaseIterable {
        case appleRaw = "apple_raw"
        case adopted
        case agentFormatted = "agent_formatted"
        case reviewed
        case postProcessed = "post_processed"
        case delivered
    }

    let audio: String
    private var samples: [Stage: String] = [:]

    init(audio: RescueAudioSummary, bytes: Int, dropped: Int) {
        self.audio = audio.fields(bytes: bytes, dropped: dropped)
    }

    mutating func sample(_ stage: Stage, _ text: String) {
        let bytes = Data(text.utf8)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        samples[stage] = "bytes=\(bytes.count) sha256=\(digest)"
    }

    func lines(takeID: UUID) -> [String] {
        let id = "takeID=\(takeID.uuidString)"
        return ["stage=audio \(id) \(audio)"] + Stage.allCases.map {
            "stage=\($0.rawValue) \(id) \(samples[$0] ?? "missing")"
        }
    }
}
#endif
