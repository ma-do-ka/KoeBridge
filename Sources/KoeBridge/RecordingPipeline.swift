#if os(macOS)
import Foundation
import KoeBridgeEngines

struct RecordMedia {
    let frames: [RecordFrame]
    let video, pcm: Data
    let audioNS: Int64
}

protocol RecordingSource: AnyObject {
    func open() async throws -> RecordDevices
    func begin(_ anchor: RecordTime, movie: URL) throws
    func finish() async throws -> RecordMedia
    func close()
}

@MainActor
final class RecordingPipeline {
    let store: RecordingStore
    let source: RecordingSource
    let recognize: (Data) async -> RecordASR
    let version: String
    let build: String
    private(set) var session: RecordSession?
    private var start: RecordTime?
    private var generation = UUID()
    private var movie: URL?

    init(store: RecordingStore, source: RecordingSource, version: String, build: String,
         recognize: @escaping (Data) async -> RecordASR) {
        self.store = store
        self.source = source
        self.version = version
        self.build = build
        self.recognize = recognize
    }

    func open(_ consent: RecordConsent) async throws {
        try store.validateDirectory(store.sessions)
        let token = generation
        let anchor = RecordTime.now()
        let devices = try await source.open()
        guard token == generation, !Task.isCancelled else { throw CancellationError() }
        let s = RecordSession(uuid: UUID(), start: anchor, devices: devices, consent: consent)
        do {
            try store.prune()
            try store.create(s)
            session = s
        } catch { close(); throw error }
    }

    func begin() throws {
        guard session != nil, start == nil else { throw RecordFailure.invalid }
        try store.validateDirectory(store.root)
        let url = store.root.appendingPathComponent(".\(UUID().uuidString).mp4")
        let anchor = RecordTime.now()
        movie = url
        try source.begin(anchor, movie: url)
        start = anchor
    }

    func finish(number: Int, label: String?) async throws {
        let token = generation
        guard let s = session, let anchor = start, let movie else { throw RecordFailure.invalid }
        defer {
            try? removeMovie(movie)
            if token == generation { self.movie = nil; start = nil }
        }
        let media = try await source.finish()
        guard token == generation, !Task.isCancelled else { throw CancellationError() }
        let asr = await recognize(media.pcm)
        guard token == generation, !Task.isCancelled else { throw CancellationError() }
        let m = try RecordManifest(key: .init(session: s.id, take: number), start: anchor,
            audioStart: anchor.at(media.audioNS), audioEnd: anchor.at(media.audioNS + Int64(media.pcm.count / 2) * 62500),
            devices: s.devices, consentID: s.consent.id, label: label, cadence: .measure(media.frames),
            frameCount: media.frames.count, version: version, build: build)
        try store.save(m, frames: media.frames, pcm: media.pcm, video: media.video, asr: asr)
        try removeMovie(movie)
        try store.prune()
        guard store.fm.fileExists(atPath: try store.folder(s.id).path) else { throw RecordFailure.storage }
    }

    private func removeMovie(_ url: URL) throws {
        try store.validateDirectory(store.root)
        if store.fm.fileExists(atPath: url.path) { try store.fm.removeItem(at: url) }
    }

    func close() {
        generation = UUID()
        source.close()
        if let movie { try? removeMovie(movie) }
        movie = nil
        start = nil
        session = nil
    }

    static func apple(_ pcm: Data) async -> RecordASR {
        let start = RecordTime.now()
        let local = AppleLocalTranscriber()
        defer { local.cancel() }
        var partials: [String] = []
        local.onUpdate = { if !$0.volatileTail.isEmpty { partials.append($0.text) } }
        var final: String?
        var kind: String?
        do {
            try await local.start()
            try local.appendPCM16(pcm)
            final = try await local.endAudioAndAwaitFinal()
        } catch let error as AppleLocalTranscriber.LocalError {
            switch error {
            case .permission: kind = "permission"
            case .unavailable: kind = "unavailable"
            case .empty: kind = "empty"
            case .finalizationTimeout: kind = "timeout"
            case .recognitionFailure: kind = "recognition"
            case .endedBeforeAudio: kind = "earlyEnd"
            @unknown default: kind = "unknown"
            }
        } catch { kind = "audio" }
        return RecordASR(start: start, end: .now(), final: final, partials: partials, errorKind: kind)
    }
}
#endif
